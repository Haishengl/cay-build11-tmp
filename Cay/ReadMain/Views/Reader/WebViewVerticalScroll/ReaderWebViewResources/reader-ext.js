// 正文自定义引擎：正则高亮匹配、规则/全局 CSS 注入、用户 JS 钩子。
// UMD：浏览器中挂到 globalThis.CayExt，node 下可 require 做纯函数测试。
(function (root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.CayExt = api;
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  const MAX_RULE_MS = 150;
  const USER_FLAGS = "imsuv";
  const HOISTED_AT_RULES = ["@keyframes", "@-webkit-keyframes", "@font-face", "@property", "@counter-style"];

  const state = {
    rules: [],
    hooks: new Map(),
    bundleHash: "",
    disabledRules: new Set(),
    reportedErrors: new Set(),
    reporter: null,
    mode: "scroll",
    isDark: false,
    suspended: false,
    matchCounts: {}
  };

  const now = () => (typeof performance !== "undefined" ? performance.now() : Date.now());

  // MARK: - 错误上报

  function report(kind, id, error) {
    const message = String(error && error.message ? error.message : error);
    const key = `${kind}:${id}:${message}`;
    if (state.reportedErrors.has(key)) return;
    state.reportedErrors.add(key);
    if (typeof state.reporter === "function") {
      try { state.reporter({ kind, id: String(id || ""), message }); } catch (_) {}
    }
  }

  function setReporter(fn) {
    state.reporter = fn;
  }

  // MARK: - 规则编译

  function sanitizeId(id) {
    return String(id || "").replace(/[^a-zA-Z0-9_-]/g, "");
  }

  function styleClass(id) {
    return `hls-${sanitizeId(id)}`;
  }

  function normalizeFlags(flags) {
    let result = "";
    for (const flag of USER_FLAGS) {
      if (String(flags || "").includes(flag)) result += flag;
    }
    if (result.includes("v")) result = result.replace("u", "");
    return result;
  }

  function compileRules(rules) {
    const compiled = [];
    (rules || []).forEach((rule, index) => {
      const id = sanitizeId(rule && rule.id);
      const style = sanitizeId(rule && rule.style);
      if (!id || !style || !rule.pattern) return;
      try {
        compiled.push({
          id,
          sourceId: String(rule.id),
          style,
          cls: `hl ${styleClass(style)}`,
          priority: index,
          regex: new RegExp(String(rule.pattern), normalizeFlags(rule.flags) + "gd"),
          noCrossParagraph: rule.noCrossParagraph !== false
        });
      } catch (error) {
        report("rule", id, error);
      }
    });
    return compiled;
  }

  // MARK: - CSS

  /// 把顶层不能嵌套的 at-rule（@keyframes 等）提取出来，其余部分包进规则选择器。
  function splitHoistedCSS(css) {
    const source = String(css || "");
    let hoisted = "";
    let nested = "";
    let i = 0;
    let depth = 0;
    let segmentStart = 0;
    while (i < source.length) {
      const ch = source[i];
      if (ch === "/" && source[i + 1] === "*") {
        const end = source.indexOf("*/", i + 2);
        i = end === -1 ? source.length : end + 2;
        continue;
      }
      if (ch === "\"" || ch === "'") {
        i = skipString(source, i);
        continue;
      }
      if (ch === "{") depth += 1;
      else if (ch === "}") depth = Math.max(0, depth - 1);
      else if (ch === "@" && depth === 0) {
        const lower = source.slice(i, i + 24).toLowerCase();
        if (HOISTED_AT_RULES.some((name) => lower.startsWith(name))) {
          const end = blockEnd(source, i);
          nested += source.slice(segmentStart, i);
          hoisted += source.slice(i, end) + "\n";
          i = end;
          segmentStart = end;
          continue;
        }
      }
      i += 1;
    }
    nested += source.slice(segmentStart);
    return { hoisted, nested };
  }

  function skipString(source, start) {
    const quote = source[start];
    let i = start + 1;
    while (i < source.length && source[i] !== quote) {
      if (source[i] === "\\") i += 1;
      if (source[i] === "\n") break;
      i += 1;
    }
    return i + 1;
  }

  function blockEnd(source, start) {
    let depth = 0;
    let i = start;
    while (i < source.length) {
      const ch = source[i];
      if (ch === "\"" || ch === "'") {
        i = skipString(source, i);
        continue;
      }
      if (ch === "/" && source[i + 1] === "*") {
        const end = source.indexOf("*/", i + 2);
        i = end === -1 ? source.length : end + 2;
        continue;
      }
      if (ch === "{") depth += 1;
      else if (ch === "}") {
        depth -= 1;
        if (depth === 0) return i + 1;
      } else if (ch === ";" && depth === 0) {
        return i + 1;
      }
      i += 1;
    }
    return source.length;
  }

  function styleCSS(style) {
    const { hoisted, nested } = splitHoistedCSS(style.css);
    const body = nested.trim();
    return `${hoisted}${body ? `.${styleClass(style.id)} {\n${body}\n}` : ""}`;
  }

  // MARK: - 设置

  function applySettings(settings, doc) {
    state.rules = compileRules(settings.highlightRules || []);
    state.isDark = !!settings.isDarkMode;
    if (!doc) return;
    const html = doc.documentElement;
    html.dataset.theme = state.isDark ? "dark" : "light";
    html.style.colorScheme = state.isDark ? "dark" : "light";
    syncStyleNode(doc, "reader-ext-font-face", settings.extFontFaceCSS || "");
    // 顺序：样式（嵌套在 .hls-<id>）→ 正文片段（顶层 CSS，可覆盖前者）
    syncSheets(doc, "hlStyle", (settings.highlightStyles || []).map((style) => [sanitizeId(style.id), styleCSS(style)]));
    syncSheets(doc, "hlBody", (settings.bodyStyles || []).map((body) => [sanitizeId(body.id), String(body.css || "")]));
  }

  function syncStyleNode(doc, id, css) {
    let node = doc.getElementById(id);
    if (!node) {
      node = doc.createElement("style");
      node.id = id;
      doc.head.appendChild(node);
    }
    if (node.textContent !== css) node.textContent = css;
  }

  /// 每条一张样式表（语法错误只影响自身），按给定顺序排在 head 末尾。
  function syncSheets(doc, dataKey, entries) {
    const attr = "data-" + dataKey.replace(/[A-Z]/g, (ch) => "-" + ch.toLowerCase());
    const wanted = new Map(entries.filter(([id]) => id));
    doc.head.querySelectorAll(`style[${attr}]`).forEach((node) => {
      if (!wanted.has(node.dataset[dataKey])) node.remove();
    });
    for (const [id, css] of wanted) {
      let node = doc.head.querySelector(`style[${attr}="${id}"]`);
      if (!node) {
        node = doc.createElement("style");
        node.dataset[dataKey] = id;
      }
      if (node.textContent !== css) node.textContent = css;
      if (node !== doc.head.lastElementChild) doc.head.appendChild(node);
    }
  }

  // MARK: - 用户脚本

  /// 返回并清空自上次调用以来各规则的命中次数（编辑器预览使用）。
  function takeMatchCounts() {
    const counts = state.matchCounts;
    state.matchCounts = {};
    return counts;
  }

  function reset(hash) {
    state.hooks.clear();
    state.bundleHash = String(hash || "");
    state.disabledRules.clear();
    state.reportedErrors.clear();
  }

  function define(kind, id, factory) {
    const key = `${kind}:${sanitizeId(id)}`;
    try {
      const hooks = factory(Object.freeze({ report: (message) => report(kind, id, message) }));
      if (hooks && typeof hooks === "object") state.hooks.set(key, hooks);
    } catch (error) {
      report(kind, id, error);
    }
  }

  function hook(kind, id, name) {
    const hooks = state.hooks.get(`${kind}:${id}`);
    const fn = hooks && hooks[name];
    return typeof fn === "function" ? fn : null;
  }

  function callHook(kind, id, name, args) {
    if (state.suspended) return undefined;
    const fn = hook(kind, id, name);
    if (!fn) return undefined;
    try {
      return fn.apply(null, args);
    } catch (error) {
      report(kind, id, error);
      return undefined;
    }
  }

  function context(extra) {
    return Object.assign({ isDark: state.isDark, mode: state.mode }, extra);
  }

  // MARK: - 匹配

  function paragraphStarts(paragraphs) {
    const starts = [];
    let cursor = 0;
    paragraphs.forEach((paragraph) => {
      starts.push(cursor);
      cursor += paragraph.length + 1;
    });
    return starts;
  }

  function paragraphIndexAt(starts, offset) {
    let low = 0;
    let high = starts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >>> 1;
      if (starts[middle] <= offset) low = middle;
      else high = middle - 1;
    }
    return low;
  }

  function groupsOf(match, start, end) {
    const indices = match.indices || [];
    const names = new Map();
    if (indices.groups) {
      for (const name of Object.keys(indices.groups)) {
        if (indices.groups[name]) names.set(indices.groups[name], name);
      }
    }
    const groups = [];
    for (let i = 1; i < indices.length; i += 1) {
      const pair = indices[i];
      if (!pair) continue;
      const groupStart = Math.max(pair[0], start);
      const groupEnd = Math.min(pair[1], end);
      if (groupEnd <= groupStart) continue;
      groups.push({ index: i, name: names.get(pair) || "", start: groupStart, end: groupEnd });
    }
    return groups;
  }

  /// 在整章文本（段落以 \n 连接）上执行所有规则，返回每段的命中片段（段内坐标）。
  function matchParagraphs(paragraphs, extra) {
    const perParagraph = paragraphs.map(() => []);
    if (!state.rules.length || !paragraphs.length) return perParagraph;
    const text = paragraphs.join("\n");
    const starts = paragraphStarts(paragraphs);

    for (const rule of state.rules) {
      if (state.disabledRules.has(rule.id)) continue;
      const began = now();
      let count = 0;
      rule.regex.lastIndex = 0;
      for (const match of text.matchAll(rule.regex)) {
        if (!match[0].length) continue;
        let start = match.index;
        let end = start + match[0].length;
        if (rule.noCrossParagraph) {
          const newline = text.indexOf("\n", start);
          if (newline !== -1 && newline < end) end = newline;
        }
        if (end <= start) continue;
        const paragraphIndex = paragraphIndexAt(starts, start);
        const info = {
          text: text.slice(start, end),
          groups: Array.from(match).slice(1),
          namedGroups: Object.assign({}, match.groups),
          paragraphIndex,
          paragraphText: paragraphs[paragraphIndex],
          rule: rule.sourceId,
          style: rule.style
        };
        const verdict = callHook("rule", rule.id, "match", [info, context(extra)]);
        if (verdict === false) continue;
        if (verdict && typeof verdict === "object") {
          const from = clampInt(verdict.start, 0, end - start, 0);
          const to = clampInt(verdict.end, from, end - start, end - start);
          end = start + to;
          start += from;
          if (end <= start) continue;
        }
        const groups = groupsOf(match, start, end);
        splitAcrossParagraphs(perParagraph, starts, paragraphs, { rule, start, end, groups, info });
        count += 1;
      }
      state.matchCounts[rule.sourceId] = (state.matchCounts[rule.sourceId] || 0) + count;
      if (now() - began > MAX_RULE_MS) {
        state.disabledRules.add(rule.id);
        report("rule", rule.id, `匹配耗时超过 ${MAX_RULE_MS}ms，本次阅读中已停用该规则`);
      }
    }
    return perParagraph;
  }

  function clampInt(value, min, max, fallback) {
    const number = Number(value);
    if (!Number.isFinite(number)) return fallback;
    return Math.min(Math.max(Math.round(number), min), max);
  }

  function splitAcrossParagraphs(perParagraph, starts, paragraphs, hit) {
    const first = paragraphIndexAt(starts, hit.start);
    const last = paragraphIndexAt(starts, hit.end - 1);
    for (let index = first; index <= last; index += 1) {
      const paragraphStart = starts[index];
      const paragraphEnd = paragraphStart + paragraphs[index].length;
      const start = Math.max(hit.start, paragraphStart);
      const end = Math.min(hit.end, paragraphEnd);
      if (end <= start) continue;
      perParagraph[index].push({
        rule: hit.rule,
        start: start - paragraphStart,
        end: end - paragraphStart,
        // 原始命中区间（段内坐标，可越界），用于判断片段是否为首/尾。
        originStart: hit.start - paragraphStart,
        originEnd: hit.end - paragraphStart,
        groups: hit.groups
          .map((group) => ({
            index: group.index,
            name: group.name,
            start: Math.max(group.start, paragraphStart) - paragraphStart,
            end: Math.min(group.end, paragraphEnd) - paragraphStart,
            originStart: group.start - paragraphStart,
            originEnd: group.end - paragraphStart
          }))
          .filter((group) => group.end > group.start),
        info: hit.info
      });
    }
  }

  // MARK: - 嵌套树

  /// 将一段内的命中构建成嵌套区间树。靠前的规则在外层；交叉区间在边界处拆分。
  function buildTree(hits, length) {
    const items = [];
    hits.forEach((hit) => {
      const match = {
        kind: "match",
        start: hit.start,
        end: hit.end,
        originStart: hit.originStart,
        originEnd: hit.originEnd,
        rank: hit.rule.priority * 2,
        hit
      };
      items.push(match);
      hit.groups.forEach((group) => {
        items.push({
          kind: "group",
          start: group.start,
          end: group.end,
          originStart: group.originStart,
          originEnd: group.originEnd,
          rank: hit.rule.priority * 2 + 1,
          hit,
          group
        });
      });
    });
    const compare = (a, b) => a.start - b.start || b.end - a.end || a.rank - b.rank;
    items.sort(compare);

    const root = { start: 0, end: length, children: [] };
    const stack = [root];
    while (items.length) {
      const item = items.shift();
      if (item.end <= item.start) continue;
      while (stack.length > 1 && stack[stack.length - 1].end <= item.start) stack.pop();
      const parent = stack[stack.length - 1];
      let node = item;
      if (item.end > parent.end) {
        node = Object.assign({}, item, { end: parent.end });
        insertSorted(items, Object.assign({}, item, { start: parent.end }), compare);
      }
      node.children = [];
      parent.children.push(node);
      stack.push(node);
    }
    return root;
  }

  function insertSorted(items, item, compare) {
    let index = items.findIndex((other) => compare(item, other) < 0);
    if (index === -1) index = items.length;
    items.splice(index, 0, item);
  }

  function partOf(start, end, node) {
    const isStart = start === node.originStart;
    const isEnd = end === node.originEnd;
    if (isStart && isEnd) return "whole";
    if (isStart) return "start";
    if (isEnd) return "end";
    return "middle";
  }

  /// 渲染一段文本 [base, base + text.length)，按树结构生成高亮元素。
  /// appendText(parent, text, offset) 由阅读器提供，负责建立源文本映射。
  function renderRun(doc, parent, text, base, tree, appendText, extra) {
    renderNode(doc, parent, text, base, base, base + text.length, tree, appendText, extra);
  }

  function renderNode(doc, parent, text, textBase, rangeStart, rangeEnd, node, appendText, extra) {
    const from = Math.max(node.start, rangeStart);
    const to = Math.min(node.end, rangeEnd);
    const slice = (a, b) => text.slice(a - textBase, b - textBase);
    let cursor = from;
    for (const child of node.children) {
      const childStart = Math.max(child.start, from);
      const childEnd = Math.min(child.end, to);
      if (childEnd <= childStart) continue;
      if (childStart > cursor) appendText(parent, slice(cursor, childStart), cursor);
      const element = createElement(doc, child, childStart, childEnd);
      renderNode(doc, element, text, textBase, childStart, childEnd, child, appendText, extra);
      parent.appendChild(element);
      if (child.kind === "match") {
        const rule = child.hit.rule;
        const info = Object.assign({ part: element.dataset.hlPart, rule: rule.sourceId, style: rule.style }, child.hit.info);
        callHook("style", rule.style, "decorate", [element, info, context(extra)]);
      }
      cursor = childEnd;
    }
    if (to > cursor) appendText(parent, slice(cursor, to), cursor);
  }

  function createElement(doc, node, start, end) {
    const element = doc.createElement("span");
    if (node.kind === "match") {
      element.className = node.hit.rule.cls;
      element.dataset.hlRule = node.hit.rule.sourceId;
      element.dataset.hlPart = partOf(start, end, node);
    } else {
      element.className = "hl-g";
      element.dataset.g = String(node.group.index);
      if (node.group.name) element.dataset.gName = node.group.name;
      element.dataset.hlPart = partOf(start, end, node);
    }
    return element;
  }

  // MARK: - 全局钩子

  /// 正文片段可以有多个，按定义顺序依次调用。
  function callAll(kind, name, args) {
    if (state.suspended) return;
    for (const key of state.hooks.keys()) {
      if (key.startsWith(kind + ":")) callHook(kind, key.slice(kind.length + 1), name, args);
    }
  }

  function decorateParagraph(paragraph, extra) {
    callAll("global", "paragraph", [paragraph, context(extra)]);
  }

  function decorateChapter(section, extra) {
    callAll("global", "chapter", [section, context(extra)]);
  }

  function hasHooks() {
    return !state.suspended && state.hooks.size > 0;
  }

  /// 在不调用任何用户钩子的情况下执行 fn（用于钩子破坏正文后的回退渲染）。
  function withoutHooks(fn) {
    const previous = state.suspended;
    state.suspended = true;
    try {
      return fn();
    } finally {
      state.suspended = previous;
    }
  }

  return {
    get bundleHash() { return state.bundleHash; },
    get mode() { return state.mode; },
    set mode(value) { state.mode = String(value || "scroll"); },
    setReporter,
    report,
    reset,
    define,
    hasHooks,
    withoutHooks,
    takeMatchCounts,
    applySettings,
    matchParagraphs,
    buildTree,
    renderRun,
    decorateParagraph,
    decorateChapter,
    // 以下导出供测试使用
    _compileRules: compileRules,
    _setRules(rules) { state.rules = compileRules(rules); },
    _splitHoistedCSS: splitHoistedCSS,
    _styleCSS: styleCSS,
    _normalizeFlags: normalizeFlags
  };
});
