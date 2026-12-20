#!/bin/sh
# 在工程根目录（有 Cay.xcodeproj 的那一层）运行：sh 合并分卷.sh
# 先把 6 个「分卷」zip 都解压到工程根目录，会得到 *.part* 文件，然后运行本脚本合并还原。
set -e
FW=Frameworks/LegadoCoreEngine.framework/lib
cat $FW/lib/modules.part* > $FW/lib/modules
cat $FW/legado-core-all.jar.part* > $FW/legado-core-all.jar
rm -f $FW/lib/modules.part* $FW/legado-core-all.jar.part*
echo "已还原：" ; ls -la $FW/lib/modules $FW/legado-core-all.jar
