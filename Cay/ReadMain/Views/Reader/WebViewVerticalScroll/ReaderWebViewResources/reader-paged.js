(() => {
  document.documentElement.classList.add("reader-paged");
  const root = document.getElementById("reader-root");
  const reader = window.Cay;
  const ext = globalThis.CayExt;
  ext.mode = "paged";
  let columns;
  let pageWidth;
  let currentPage;
  let chapter;
  let speech = { start: 0, length: 0, color: "", title: false };
  let speechParagraphs;
  const stride = () => pageWidth + 2;

  function pageStarts(paragraphs) {
    const starts = [0];
    const range = document.createRange();
    const columnLeft = columns.getBoundingClientRect().left;
    const pageAt = (rect) => Math.floor((rect.left - columnLeft + 1) / stride());
    const hasArea = (rect) => rect.width > 0 && rect.height > 0;
    let paragraphStart = 0;
    root.querySelectorAll(".para").forEach((paragraph, index) => {
      let firstPageOfParagraph;
      function recordStart(page, offset) {
        firstPageOfParagraph ??= page;
        starts[page] ??= page === firstPageOfParagraph ? paragraphStart : paragraphStart + offset;
      }

      function visit(node) {
        const source = reader.sourceRange(node);
        if (node.nodeType === Node.TEXT_NODE && source) {
          range.selectNodeContents(node);
          const pages = [...new Set(Array.from(range.getClientRects()).filter(hasArea).map(pageAt))]
            .sort((a, b) => a - b);
          if (!pages.length) return;
          const [first, ...following] = pages;
          recordStart(first, source.start);
          for (const page of following) {
            let low = 0;
            let high = node.length;
            while (low < high) {
              const middle = (low + high) >>> 1;
              range.setStart(node, 0);
              range.setEnd(node, middle + 1);
              const crosses = Array.from(range.getClientRects()).some((rect) => hasArea(rect) && pageAt(rect) >= page);
              if (crosses) high = middle;
              else low = middle + 1;
            }
            recordStart(page, source.start + low);
          }
        } else if (source) {
          // A comment wrapper can fragment separately from the image it displays.
          const images = node.matches(".reader-comment") ? Array.from(node.querySelectorAll("img")) : [];
          const fragments = (images.length ? images : [node]).flatMap((element) => Array.from(element.getClientRects()));
          for (const fragment of fragments) {
            if (hasArea(fragment)) recordStart(pageAt(fragment), source.start);
          }
        } else {
          node.childNodes.forEach(visit);
        }
      }
      paragraph.childNodes.forEach(visit);
      paragraphStart += paragraphs[index].length + 1;
    });
    return starts;
  }

  async function install({ payload, settings, width, height }, measure) {
    pageWidth = width;
    currentPage = 0;
    if (speech.length) CSS.highlights.delete("reader-speech");
    if (speech.color) root.style.removeProperty("--paged-highlight");
    speech = { start: 0, length: 0, color: "", title: false };
    speechParagraphs = undefined;
    reader.applySettings(settings);
    document.documentElement.style.setProperty("--paged-height", height + "px");
    root.style.width = width + "px";
    root.style.height = height + "px";
    columns = document.createElement("div");
    columns.className = "paged-columns";
    columns.style.width = width + "px";
    columns.style.height = height + "px";
    columns.style.columnWidth = width + "px";
    chapter = reader.renderChapter(payload);
    const images = Array.from(chapter.querySelectorAll("img"));
    const title = chapter.querySelector(".chapter-title-html");
    if (title?.shadowRoot) images.push(...title.shadowRoot.querySelectorAll("img"));
    columns.appendChild(chapter);
    root.replaceChildren(columns);
    // Force style resolution before awaiting the fonts used by the new chapter.
    columns.getBoundingClientRect();
    await Promise.all([document.fonts.ready, reader.titleAssetsReady(chapter), ...images.map((image) =>
      image.decode().catch(() => {}) // Retain WebKit's broken-image rendering at its actual size.
    )]);
    if (!measure) return true;
    const paragraphs = payload.state === "loaded" ? reader.normalizedParagraphs(payload.text) : [];
    const text = paragraphs.join("\n");
    const starts = pageStarts(paragraphs);
    // WebKit includes trailing columns created by margins in scrollWidth. Only
    // source content establishes a page boundary, and every interior column needs one.
    for (let page = 0; page < starts.length; page += 1) {
      if (!Number.isInteger(starts[page])) {
        throw new Error(`WebKit produced a column without a text boundary (column ${page + 1})`);
      }
    }
    return JSON.stringify({ text, starts, paragraphLengths: paragraphs.map((paragraph) => paragraph.length) });
  }

  function positionPage(page) {
    columns.style.transformOrigin = "top left";
    columns.style.transform = "translateX(" + (-page * stride()) + "px)";
  }

  function visibleGlassSlots() {
    if (!chapter || !document.documentElement.classList.contains("native-glass-cards")) {
      return [];
    }
    const rootRect = root.getBoundingClientRect();
    const slots = [];
    chapter.querySelectorAll(".comment-glass-slot").forEach((slot) => {
      const commentIndex = Number(slot.dataset.commentIndex);
      if (!Number.isInteger(commentIndex)) return;
      const rect = slot.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return;
      const x = rect.left - rootRect.left;
      const y = rect.top - rootRect.top;
      const centerX = x + rect.width * 0.5;
      if (centerX < 0 || centerX > pageWidth) return;
      if (y + rect.height <= 0 || y >= rootRect.height) return;
      slots.push({
        commentIndex,
        x,
        y,
        width: rect.width,
        height: rect.height
      });
    });
    return slots;
  }

  function show(page, start, length, color, title) {
    root.style.width = pageWidth + "px";
    if (currentPage !== page) {
      currentPage = page;
      positionPage(page);
    }
    highlight(start, length, color, title);
    return visibleGlassSlots();
  }

  function showStrip(startPage, count) {
    const safeCount = Math.max(1, count | 0);
    const stripWidth = safeCount * pageWidth + Math.max(0, safeCount - 1) * 2;
    root.style.width = stripWidth + "px";
    columns.style.transformOrigin = "top left";
    columns.style.transform = "translateX(" + (-startPage * stride()) + "px)";
    currentPage = startPage;
    columns.getBoundingClientRect();
    return true;
  }

  function highlight(start, length, color, title) {
    if (speech.title !== title) chapter.classList.toggle("paged-title-highlight", title);
    if (speech.color !== color) {
      if (color) root.style.setProperty("--paged-highlight", color);
      else root.style.removeProperty("--paged-highlight");
    }
    const rangeChanged = speech.start !== start || speech.length !== length;
    speech = { start, length, color, title };
    if (!rangeChanged) return true;
    CSS.highlights.delete("reader-speech");
    if (length <= 0) return true;
    if (!speechParagraphs) {
      let offset = 0;
      speechParagraphs = Array.from(chapter.querySelectorAll(".para"), (paragraph) => {
        const start = offset;
        const end = start + Number(paragraph.dataset.rawLength);
        offset = end + 1;
        return { paragraph, start, end };
      });
    }
    let low = 0;
    let high = speechParagraphs.length;
    while (low < high) {
      const middle = (low + high) >>> 1;
      if (speechParagraphs[middle].end <= start) low = middle + 1;
      else high = middle;
    }
    const highlights = new Highlight();
    for (let index = low; index < speechParagraphs.length; index += 1) {
      const { paragraph, start: paragraphStart } = speechParagraphs[index];
      if (paragraphStart >= start + length) break;
      const walker = document.createTreeWalker(paragraph, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const source = reader.sourceRange(node);
        if (!source) continue;
        // Text inside a comment decoration is outside the chapter's text coordinate space.
        if (node.parentElement.closest(".comment-node, .reader-comment")) continue;
        const offset = paragraphStart + source.start;
        const from = Math.max(start, offset);
        const to = Math.min(start + length, paragraphStart + source.end);
        if (to <= from) continue;
        const range = document.createRange();
        range.setStart(node, from - offset);
        range.setEnd(node, to - offset);
        highlights.add(range);
      }
    }
    CSS.highlights.set("reader-speech", highlights);
    return true;
  }

  function post(type, payload) {
    window.webkit?.messageHandlers?.cayReaderPage?.postMessage({ type, page: currentPage, ...payload });
  }

  ext.setReporter((error) => post("extError", error));
  document.addEventListener("selectionchange", () => post("selection", { active: !getSelection().isCollapsed }));
  document.addEventListener("click", (event) => {
    const comment = event.target.closest?.(".comment-node");
    if (comment) {
      event.preventDefault();
      post("comment", { index: Number(comment.dataset.commentIndex) });
      return;
    }
    if (getSelection().isCollapsed) post("tap", { x: event.clientX, y: event.clientY });
  });
  window.CayPaged = { install, show, showStrip, highlight, visibleGlassSlots };
})();
