#!/usr/bin/env bash
# Compile WidgetModel.kt + WidgetModelCheck.kt with the Kotlin compiler bundled in Gradle and run it on the host JVM.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GL="${GRADLE_LIB:-$(ls -d /opt/gradle-*/lib 2>/dev/null | head -1)}"
[ -d "$GL" ] || { echo "SKIP: no Gradle lib dir (set GRADLE_LIB)"; exit 0; }
CP=$(ls "$GL"/kotlin-compiler-embeddable-*.jar "$GL"/kotlin-stdlib-*.jar "$GL"/kotlin-script-runtime-*.jar "$GL"/kotlin-reflect-*.jar "$GL"/kotlin-daemon-embeddable-*.jar "$GL"/trove4j-*.jar "$GL"/kotlinx-coroutines-core-jvm-*.jar | tr '\n' ':')
ANN=$(find /opt/android/sdk -name 'annotations-13*.jar' 2>/dev/null | head -1)
STD=$(ls "$GL"/kotlin-stdlib-*.jar | head -1)
OUT="$(mktemp -d)"
java -cp "$CP$ANN" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -cp "$STD" -d "$OUT" \
  "$ROOT/mobile/android/app/src/main/kotlin/com/bronxcurbwatch/WidgetModel.kt" "$ROOT/tools/gaps/WidgetModelCheck.kt" 2>&1 | grep -v '^warning' || true
java -cp "$OUT:$STD" WidgetModelCheckKt
