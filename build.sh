#!/usr/bin/env bash
#
# בונה libwpe + WPE WebKit מהמקור ומתקין ל-PREFIX (ברירת מחדל /opt/wpe-sdk).
# רץ בתוך קונטיינר debian:bookworm (ב-CI וגם ידנית). מתוכנן ל-4 ליבות.
#
# חובה: DEVELOPER_MODE=ON — רק כך WebKit מכבד את WEBKIT_EXEC_PATH,
# שדרכו flutter_inappwebview_linux מפנה את תהליכי העזר לנתיב ההפצה.
#
set -euo pipefail

# חובה לפני כל cd — ב-CI הסקריפט מופעל בנתיב יחסי
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- גרסאות (ניתן לעקוף דרך משתני סביבה מה-workflow) ----
WPE_WEBKIT_VERSION="${WPE_WEBKIT_VERSION:-2.48.7}"
WPE_WEBKIT_SHA256="${WPE_WEBKIT_SHA256:-cecf49844dfba7ccf53d64b32cb8cf2cbd69eb5ec9080b1c6e52f9d1ee87b690}"
LIBWPE_VERSION="${LIBWPE_VERSION:-1.16.3}"
LIBWPE_SHA256="${LIBWPE_SHA256:-c880fa8d607b2aa6eadde7d6d6302b1396ebc38368fe2332fa20e193c7ee1420}"

PREFIX="${PREFIX:-/opt/wpe-sdk}"
SRC_DIR="${SRC_DIR:-/tmp/wpe-src}"
JOBS="${JOBS:-$(nproc)}"
# תקציב זמן ל-ninja (לדוגמה 320m). ריק = ללא הגבלה. מאפשר שמירת ccache
# לפני שה-job נחתך במגבלת 6 שעות, כדי שריצה חוזרת תמשיך מהמטמון.
NINJA_TIMEOUT="${NINJA_TIMEOUT:-}"
DOWNLOAD_BASE="${DOWNLOAD_BASE:-https://wpewebkit.org/releases}"

echo "==> WPE WebKit ${WPE_WEBKIT_VERSION} / libwpe ${LIBWPE_VERSION} -> ${PREFIX} (jobs=${JOBS})"
mkdir -p "${SRC_DIR}" "${PREFIX}"

# ---- כלים בסיסיים להורדה ואימות ----
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    ca-certificates curl xz-utils file ccache

# ---- הורדה + אימות sha256 + חילוץ ----
cd "${SRC_DIR}"
fetch() { # out url sha
    local out="$1" url="$2" sha="$3"
    [ -f "${out}" ] || curl -fSL --retry 3 --retry-delay 5 -o "${out}" "${url}"
    echo "${sha}  ${out}" | sha256sum -c -
}
fetch "libwpe-${LIBWPE_VERSION}.tar.xz"     "${DOWNLOAD_BASE}/libwpe-${LIBWPE_VERSION}.tar.xz"     "${LIBWPE_SHA256}"
fetch "wpewebkit-${WPE_WEBKIT_VERSION}.tar.xz" "${DOWNLOAD_BASE}/wpewebkit-${WPE_WEBKIT_VERSION}.tar.xz" "${WPE_WEBKIT_SHA256}"

rm -rf "libwpe-${LIBWPE_VERSION}" "wpewebkit-${WPE_WEBKIT_VERSION}"
tar xf "libwpe-${LIBWPE_VERSION}.tar.xz"
tar xf "wpewebkit-${WPE_WEBKIT_VERSION}.tar.xz"

WEBKIT_SRC="${SRC_DIR}/wpewebkit-${WPE_WEBKIT_VERSION}"

# ---- תלויות בנייה: רשימת ה-apt הרשמית והמתוחזקת של WebKit עצמו ----
# בטוח יותר מלנחש חבילות-dev ידנית; מותקנות גם תלויות של כלים שלא נבנה — זניח.
# ה-tarball הרשמי של WPE לא כולל Tools/glib, אך dependencies/apt של WPE
# מפנה אליו (רשימת הבסיס המשותפת ל-GTK/WPE) — שולפים אותו מה-tag התואם.
GLIB_DEPS="${WEBKIT_SRC}/Tools/glib/dependencies/apt"
if [ ! -f "${GLIB_DEPS}" ]; then
    mkdir -p "$(dirname "${GLIB_DEPS}")"
    curl -fSL -o "${GLIB_DEPS}" \
        "https://raw.githubusercontent.com/WebKit/WebKit/wpewebkit-${WPE_WEBKIT_VERSION}/Tools/glib/dependencies/apt"
fi
"${WEBKIT_SRC}/Tools/wpe/install-dependencies"

# ---- Backport: preserve DMA-BUF modifiers when importing to GBM ----
# WPE WebKit 2.48.7 imports DMA-BUFs with GBM_BO_IMPORT_FD, which drops
# multi-plane layout information and DRM modifiers. On modern Intel GPUs
# this can make WebView frames render as corrupted vertical stripes.
#
# Newer WebKit uses GBM_BO_IMPORT_FD_MODIFIER and passes the plane FDs,
# strides, offsets and modifier. Backport that behavior to 2.48.7.
cd "${WEBKIT_SRC}"
echo "==> applying DMA-BUF modifier import backport"

python3 <<'PY'
from pathlib import Path

path = Path("Source/WebKit/WPEPlatform/wpe/WPEBufferDMABuf.cpp")
text = path.read_text()

old_format_check = "        if (priv->format != DRM_FORMAT_ARGB8888 && priv->format != DRM_FORMAT_XRGB8888 && priv->modifier != DRM_FORMAT_MOD_LINEAR && priv->modifier != DRM_FORMAT_MOD_INVALID) {"
new_format_check = "        if (priv->format != DRM_FORMAT_ARGB8888 && priv->format != DRM_FORMAT_XRGB8888) {"

old = """        struct gbm_import_fd_data fdData = { priv->fds[0].value(), width, height, priv->strides[0], priv->format };
        priv->bufferObject = gbm_bo_import(priv->device.value(), GBM_BO_IMPORT_FD, &fdData, GBM_BO_USE_RENDERING | GBM_BO_USE_LINEAR);
        if (!priv->bufferObject) {
            g_set_error_literal(error, WPE_BUFFER_ERROR, WPE_BUFFER_ERROR_IMPORT_FAILED, "Failed to import buffer to pixels_buffer: gbm_bo_import failed");
            return nullptr;
        }"""

new = """        uint32_t planeCount = static_cast<uint32_t>(priv->fds.size());
        struct gbm_import_fd_modifier_data fdModifierData = {
            width,
            height,
            priv->format,
            planeCount, {
                priv->fds[0].value(),
                planeCount > 1 ? priv->fds[1].value() : -1,
                planeCount > 2 ? priv->fds[2].value() : -1,
                planeCount > 3 ? priv->fds[3].value() : -1
            }, {
                static_cast<int>(priv->strides[0]),
                planeCount > 1 ? static_cast<int>(priv->strides[1]) : 0,
                planeCount > 2 ? static_cast<int>(priv->strides[2]) : 0,
                planeCount > 3 ? static_cast<int>(priv->strides[3]) : 0
            }, {
                static_cast<int>(priv->offsets[0]),
                planeCount > 1 ? static_cast<int>(priv->offsets[1]) : 0,
                planeCount > 2 ? static_cast<int>(priv->offsets[2]) : 0,
                planeCount > 3 ? static_cast<int>(priv->offsets[3]) : 0
            },
            priv->modifier
        };

        priv->bufferObject = gbm_bo_import(priv->device.value(), GBM_BO_IMPORT_FD_MODIFIER, &fdModifierData, 0);
        if (!priv->bufferObject) {
            g_set_error_literal(error, WPE_BUFFER_ERROR, WPE_BUFFER_ERROR_IMPORT_FAILED, "Failed to import buffer to pixels_buffer: gbm_bo_import failed");
            return nullptr;
        }"""

count = text.count(old)
format_check_count = text.count(old_format_check)
if count != 1 or format_check_count != 1:
    raise SystemExit(
        "Expected exactly one WPE 2.48.7 import block and format check, "
        f"found import={count}, format_check={format_check_count}"
    )

text = text.replace(old_format_check, new_format_check, 1)
path.write_text(text.replace(old, new, 1))

print("DMA-BUF modifier backport applied successfully")
PY

grep -q 'GBM_BO_IMPORT_FD_MODIFIER' \
    "${WEBKIT_SRC}/Source/WebKit/WPEPlatform/wpe/WPEBufferDMABuf.cpp" || {
    echo "ERROR: DMA-BUF modifier backport was not applied" >&2
    exit 1
}

# ---- Patch: print-to-PDF ל-WPE (ui.exportPdf של תוספי אוצריא בלינוקס) ----
echo "==> applying print-to-pdf patch"
python3 "${SCRIPT_DIR}/patches/print-to-pdf/apply.py" "${WEBKIT_SRC}"

grep -q 'webkit_otzaria_web_view_print_to_pdf' \
    "${WEBKIT_SRC}/Source/WebKit/UIProcess/API/wpe/WebKitOtzariaPrint.cpp" || {
    echo "ERROR: print-to-pdf patch was not applied" >&2
    exit 1
}

echo "==> restoring WPE native context-menu dispatch"
python3 "${SCRIPT_DIR}/patches/context-menu/apply.py" "${WEBKIT_SRC}"

echo "==> enabling WPE native text clipboard"
python3 "${SCRIPT_DIR}/patches/clipboard/apply.py" "${WEBKIT_SRC}"

# ---- DEVELOPER_MODE מוסיף add_subdirectory(flatpak) ו-add_subdirectory(PerformanceTests) ----
# שני התיקיות האלה חסרות ב-tarball הרשמי של WPE (לא נחוצות לבנייה עצמה) —
# placeholder ריק מספיק כדי ש-CMake לא ייכשל.
mkdir -p "${WEBKIT_SRC}/Tools/flatpak" "${WEBKIT_SRC}/PerformanceTests"
touch "${WEBKIT_SRC}/Tools/flatpak/CMakeLists.txt" "${WEBKIT_SRC}/PerformanceTests/CMakeLists.txt"

# ---- ccache ----
# רק דרך masquerade (סימלינקים ב-PATH). אסור CC="ccache gcc" דו-מילתי:
# ה-preprocessor של ה-IDL מריץ "$CXX -E" ומקבל "ccache -E" → כל קבצי ה-JS
# bindings יוצאים ריקים והקומפילציה נופלת על "No such file".
export PATH="/usr/lib/ccache:${PATH}"
export CCACHE_DIR="${CCACHE_DIR:-/ccache}"
ccache --max-size="${CCACHE_MAXSIZE:-6G}" >/dev/null 2>&1 || true
ccache -z >/dev/null 2>&1 || true
unset CC CXX

export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export LD_LIBRARY_PATH="${PREFIX}/lib:${LD_LIBRARY_PATH:-}"

# ---- 1) libwpe (meson) ----
echo "==> building libwpe"
cd "${SRC_DIR}/libwpe-${LIBWPE_VERSION}"
rm -rf _build
meson setup _build --prefix="${PREFIX}" --libdir=lib --buildtype=release
ninja -C _build
ninja -C _build install

# ---- 2) WPE WebKit (cmake/ninja) ----
# DEVELOPER_MODE נדרש עבור WEBKIT_EXEC_PATH, אך הוא מדליק CMAKE_EXPORT_COMPILE_COMMANDS
# שיוצר חוקי clangd התלויים ב-Tools/clangd — סקריפטים שאינם כלולים ב-tarball הרשמי.
# CLANGD_AUTO_SETUP=OFF לבדו לא מספיק — חובה לכבות את ה-export עצמו.
echo "==> configuring WPE WebKit"
cd "${WEBKIT_SRC}"
cmake -S . -B _build -G Ninja \
    -DPORT=WPE \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DLIB_INSTALL_DIR="${PREFIX}/lib" \
    -DDEVELOPER_MODE=ON \
    -DDEVELOPER_MODE_FATAL_WARNINGS=OFF \
    -DCMAKE_EXPORT_COMPILE_COMMANDS=OFF \
    -DCLANGD_AUTO_SETUP=OFF \
    -DENABLE_WPE_PLATFORM=ON \
    -DENABLE_WPE_PLATFORM_HEADLESS=ON \
    -DENABLE_WPE_PLATFORM_WAYLAND=OFF \
    -DENABLE_WPE_PLATFORM_DRM=OFF \
    -DENABLE_BUBBLEWRAP_SANDBOX=OFF \
    -DENABLE_DOCUMENTATION=OFF \
    -DENABLE_INTROSPECTION=OFF \
    -DENABLE_MINIBROWSER=OFF \
    -DENABLE_COG=OFF \
    -DENABLE_API_TESTS=OFF \
    -DENABLE_LAYOUT_TESTS=OFF \
    -DUSE_LIBBACKTRACE=OFF \
    -DENABLE_WPE_QT_API=OFF \
    -DUSE_QT6=OFF \
    -DENABLE_THUNDER=OFF \
    -DENABLE_GAMEPAD=OFF \
    -DENABLE_WEBDRIVER=OFF \
    -DENABLE_SPEECH_SYNTHESIS=OFF \
    -DENABLE_JSC_RESTRICTED_OPTIONS_BY_DEFAULT=OFF

# ---- יצירת ה-bindings עד הסוף לפני הקומפילציה ----
# ב-WPE 2.48.7 קובץ JS<partial>.cpp (stub ריק של partial interface, שם עם '+')
# נרשם כמקור לקומפילציה אך מדי פעם לא נוצר, והבנייה נכשלת על "No such file".
# מייצרים את כל ה-bindings, ואז משלימים stub ריק לכל partial שחסר — בדיוק התוכן
# ש-GenerateEmptyHeaderAndCpp כותב עבור partial (הקובץ נטול קוד ממילא).
echo "==> generating WebCore bindings"
ninja -C _build WebCoreBindings WebCoreTestSupportBindings
_ds="_build/WebCore/DerivedSources"
while IFS= read -r _idl; do
    _js="${_ds}/JS$(basename "${_idl}" .idl)"
    for _f in "${_js}.cpp" "${_js}.h"; do
        [ -f "${_f}" ] || printf '/* generated empty stub for partial interface */\n' > "${_f}"
    done
done < <(find Source/WebCore -name '*+*.idl')

echo "==> building WPE WebKit"
if [ -n "${NINJA_TIMEOUT}" ]; then
    set +e
    timeout "${NINJA_TIMEOUT}" ninja -C _build -j "${JOBS}"
    rc=$?
    set -e
    ccache -s || true
    if [ "${rc}" -ne 0 ]; then
        if [ "${rc}" -eq 124 ]; then
            echo "::warning::ninja הגיע לתקציב ${NINJA_TIMEOUT}; ה-ccache נשמר — הריצו שוב כדי להמשיך מהמטמון." >&2
        fi
        exit "${rc}"
    fi
else
    ninja -C _build -j "${JOBS}"
fi
ninja -C _build install
ccache -s || true

# ---- 3) Bill-of-materials בתוך ה-prefix ----
. /etc/os-release 2>/dev/null || true
cat > "${PREFIX}/VERSIONS" <<EOF
# Otzaria WPE runtime — bill of materials
wpewebkit    = ${WPE_WEBKIT_VERSION}  sha256=${WPE_WEBKIT_SHA256}
libwpe       = ${LIBWPE_VERSION}  sha256=${LIBWPE_SHA256}
built_on     = ${PRETTY_NAME:-unknown}
glibc        = $(ldd --version 2>/dev/null | head -1 | awk '{print $NF}')
build_date   = $(date -u +%Y-%m-%dT%H:%M:%SZ)
key_flags    = DEVELOPER_MODE=ON ENABLE_WPE_PLATFORM=ON ENABLE_WPE_PLATFORM_HEADLESS=ON ENABLE_BUBBLEWRAP_SANDBOX=OFF
media        = GStreamer (ברירת המחדל של WPE — כלול)
EOF
echo "==> done. VERSIONS:"
cat "${PREFIX}/VERSIONS"
