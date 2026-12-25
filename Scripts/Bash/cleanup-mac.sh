#!/bin/bash
# ═════════════════════════════════════════════════════════════════════════════
#  cleanup-mac.sh
#  Borra las cachés de aplicaciones, de herramientas de desarrollo y de
#  Android, sin tocar el SDK, los emuladores ni los proyectos.
#
#  Uso:
#    bash cleanup-mac.sh          # borra todas las cachés, sin preguntar
#    bash cleanup-mac.sh --dry    # simulación: solo lista
#
#  Reglas de seguridad:
#    - Solo borra dentro de las rutas que habilita is_allowed.
#    - Saltea las cachés que un programa abierto está usando.
#    - No sigue symlinks y no usa sudo.
# ═════════════════════════════════════════════════════════════════════════════

# Si lo corrieron con `sh`, relanzar con bash (usa sintaxis de bash)
if [ -z "${BASH_VERSION:-}" ] || shopt -oq posix 2>/dev/null; then
    exec env -u POSIXLY_CORRECT bash "$0" "$@"
fi

set -euo pipefail

# ── Colores ──────────────────────────────────────────────
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
CYAN=$'\033[0;36m'
BOLD=$'\033[1m'
NC=$'\033[0m' # No Color

die()  { printf '%s❌ %s%s\n' "$RED" "$*" "$NC" >&2; exit 1; }
warn() { printf '  %s⚠️  %s%s\n' "$YELLOW" "$*" "$NC"; }
note() { printf '  %s\n' "$*"; }
title() { printf '\n%s%s▶ %s%s\n' "$BOLD" "$CYAN" "$*" "$NC"; }

# ── Opciones ─────────────────────────────────────────────
APPLY=1
for arg in "$@"; do
    case "$arg" in
        --dry) APPLY=0 ;;
        -h|--help)
            printf 'Uso: %s [--dry]\n' "${0##*/}"
            printf '  sin flags  borra todas las cachés, sin preguntar\n'
            printf '  --dry      simulación, no borra nada\n'
            exit 0
            ;;
        *) die "Opción desconocida: $arg (usá --dry o --help)" ;;
    esac
done

# ── Chequeos previos ─────────────────────────────────────
[ "$(uname -s)" = "Darwin" ] || die "Este script es solo para macOS."
[ "$(id -u)" -ne 0 ] || die "No lo corras con sudo ni como root."
case "${HOME:-}" in
    /?*) [ -d "$HOME" ] || die "No existe HOME: $HOME" ;;
    *) die "HOME no es una ruta absoluta." ;;
esac
HOME="${HOME%/}"

# ── Rutas ────────────────────────────────────────────────
CACHES="$HOME/Library/Caches"
SUPPORT="$HOME/Library/Application Support"
CONTAINERS="$HOME/Library/Containers"
XCODE="$HOME/Library/Developer/Xcode"
SIMULATORS="$HOME/Library/Developer/CoreSimulator"
BACKUPS="$SUPPORT/MobileSync/Backup"
GRADLE_DISTS="$HOME/.gradle/wrapper/dists"
AVDS="$HOME/.android/avd"

TOTAL_KB=0
SUMMARY=()
OPEN_FILES="$(mktemp)"
trap 'rm -f "$OPEN_FILES"' EXIT

# ── Tamaños y fechas ─────────────────────────────────────
size_kb() {
    { du -sk "$1" 2>/dev/null || true; } | awk 'END { print $1 + 0 }'
}

human() {
    LC_ALL=C awk -v kb="$1" 'BEGIN {
        if (kb >= 1048576) printf "%.2f GB", kb / 1048576
        else printf "%.1f MB", kb / 1024
    }'
}

# Pasa un tamaño con unidad a KB
to_kb() {
    LC_ALL=C awk -v n="$1" -v unit="$2" 'BEGIN {
        factor["B"] = 1 / 1024; factor["KB"] = 1; factor["MB"] = 1024
        factor["GB"] = 1048576; factor["TB"] = 1073741824
        printf "%d", n * factor[unit]
    }'
}

free_kb() { df -k / | awk 'END { print $4 }'; }

format_date() {
    local days=(Dom Lun Mar Mié Jue Vie Sáb)
    printf '%s %s' "${days[$(/bin/date -r "$1" +%w)]}" \
        "$(/bin/date -r "$1" '+%d/%m %H:%M')"
}

print_size() { printf '  %12s  %s\n' "$(human "$1")" "${2/#$HOME/~}"; }

# ── Protecciones ─────────────────────────────────────────
# Lista cerrada: lo que no está acá no se borra nunca.
is_allowed() {
    case "$1" in
        */../*|*/..|*/./*|*/.|*/) return 1 ;;
        "$CACHES"/?*) return 0 ;;
        "$SUPPORT"/?*) is_support_cache "$1" ;;
        "$CONTAINERS"/?*/Data/Library/Caches/?*) return 0 ;;
        "$XCODE/DerivedData"|"$XCODE/DocumentationCache") return 0 ;;
        "$XCODE/UserData/Previews") return 0 ;;
        "$XCODE"/*" DeviceSupport") return 0 ;;
        "$SIMULATORS/Caches") return 0 ;;
        "$HOME/.gradle/caches"|"$HOME/.gradle/daemon") return 0 ;;
        "$HOME/.gradle/.tmp"|"$GRADLE_DISTS"/?*) return 0 ;;
        "$HOME/.android/cache"|"$HOME/.android/build-cache") return 0 ;;
        "$HOME/.npm/_"?*|"$HOME/.bun/install/cache") return 0 ;;
        "$HOME/.pyenv/cache"|"$HOME/.nvm/.cache") return 0 ;;
        "$HOME/.cargo/registry/"?*|"$HOME/.cargo/git/checkouts") return 0 ;;
        "$HOME/.cache/"?*) return 0 ;;
        *) return 1 ;;
    esac
}

# Cachés que los navegadores y las apps web guardan junto a sus datos
SUPPORT_CACHES=(
    "Cache" "Code Cache" "GPUCache" "ShaderCache" "GrShaderCache"
    "GraphiteDawnCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache"
    "CachedData" "CachedExtensionVSIXs" "component_crx_cache"
    "extensions_crx_cache"
)

is_support_cache() {
    local name
    # Una carpeta "Cache" sin Cache_Data puede ser de otro tipo de app
    [ "${1##*/}" != "Cache" ] || [ -d "$1/Cache_Data" ] || return 1
    for name in "${SUPPORT_CACHES[@]}"; do
        [ "${1##*/}" != "$name" ] || return 0
    done
    return 1
}

# Cachés de macOS, y carpetas que guardan algo más que caché: navegadores de
# tests y JDKs.
is_excluded_cache() {
    case "$1" in
        com.apple.*|CloudKit|FamilyCircle|familycircled|GameKit) return 0 ;;
        GeoServices|PassKit|askpermissiond|Animoji) return 0 ;;
        ms-playwright*|Cypress|Coursier) return 0 ;;
        *) return 1 ;;
    esac
}

# Cachés con categoría propia en este script
has_own_category() {
    case "$1" in
        Google|JetBrains|pypoetry) return 0 ;;
        Homebrew|CocoaPods|Yarn|pnpm|pip) return 0 ;;
        *) return 1 ;;
    esac
}

# Archivos abiertos, más los comandos en ejecución con sus argumentos
refresh_open_files() {
    /usr/sbin/lsof -w -n -P -u "$(id -un)" -Fn > "$OPEN_FILES" 2>/dev/null \
        || true
    [ -s "$OPEN_FILES" ] || die "lsof no respondió: no sé qué está en uso."
    /bin/ps -axww -o command= >> "$OPEN_FILES"
}

in_use() {
    grep -qF -- "$1/" "$OPEN_FILES" || grep -qxF -- "n$1" "$OPEN_FILES"
}

# ── Borrado ──────────────────────────────────────────────
record() {
    TOTAL_KB=$((TOTAL_KB + $2))
    SUMMARY+=("$(printf '%12s  %s' "$(human "$2")" "$1")")
}

# clean_paths <categoría> <ruta>...
clean_paths() {
    local name="$1" path kb total=0 freed=0
    local targets=()
    shift
    for path in "$@"; do
        [ -e "$path" ] || continue
        if [ -L "$path" ]; then
            warn "Es un symlink, se saltea: ${path/#$HOME/~}"
        elif ! is_allowed "$path"; then
            warn "Ruta no habilitada, se saltea: ${path/#$HOME/~}"
        elif in_use "$path"; then
            warn "En uso, se saltea: ${path/#$HOME/~}"
        else
            targets+=("$path")
        fi
    done
    if [ "${#targets[@]}" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi

    while IFS=$'\t' read -r kb path; do
        print_size "$kb" "$path"
        total=$((total + kb))
    done < <(
        for path in "${targets[@]}"; do
            printf '%s\t%s\n' "$(size_kb "$path")" "$path"
        done | sort -rn
    )
    note "Subtotal: $(human "$total")"

    if [ "$APPLY" -eq 0 ]; then
        record "$name" "$total"
        return 0
    fi

    # Un programa pudo abrirse mientras se medían los tamaños
    refresh_open_files
    for path in "${targets[@]}"; do
        if in_use "$path"; then
            warn "En uso, se saltea: ${path/#$HOME/~}"
            continue
        fi
        kb="$(size_kb "$path")"
        rm -rf -- "$path" 2>/dev/null \
            || warn "No se pudo borrar todo: ${path/#$HOME/~}"
        [ ! -e "$path" ] || kb=$((kb - $(size_kb "$path")))
        freed=$((freed + kb))
    done
    record "$name" "$freed"
    note "${GREEN}Borrado: $(human "$freed")${NC}"
}

# clean_with <categoría> <KB estimados> <comando>...
clean_with() {
    local name="$1" kb="$2"
    shift 2
    if [ "$APPLY" -eq 1 ] && ! "$@" < /dev/null; then
        warn "Falló: $*"
        return 0
    fi
    record "$name" "$kb"
}

# ── Categorías que se limpian ────────────────────────────
clean_general_caches() {
    title "Cachés de aplicaciones (~/Library/Caches)"
    local path name paths=()
    # De pypoetry, solo las descargas: al lado están los entornos virtuales
    for path in "$CACHES"/* "$CACHES/Google"/* \
        "$CACHES/pypoetry/cache" "$CACHES/pypoetry/artifacts"; do
        name="${path##*/}"
        is_excluded_cache "$name" && continue
        has_own_category "$name" && continue
        case "$path" in "$CACHES/Google/AndroidStudio"*) continue ;; esac
        paths+=("$path")
    done
    if [ "${#paths[@]}" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi
    clean_paths "Cachés de aplicaciones" "${paths[@]}"
}

clean_support_caches() {
    title "Cachés de navegadores y apps web (Application Support)"
    local path name names=() paths=()
    for name in "${SUPPORT_CACHES[@]}"; do
        [ "${#names[@]}" -eq 0 ] || names+=(-o)
        names+=(-name "$name")
    done
    while IFS= read -r path; do
        is_support_cache "$path" || continue
        paths+=("$path")
    done < <(
        find "$SUPPORT" -maxdepth 5 \
            \( -path "$SUPPORT/MobileSync" -o -path "$SUPPORT/com.apple.*" \) \
            -prune -o -type d \( "${names[@]}" \) -prune -print \
            2>/dev/null || true
    )
    if [ "${#paths[@]}" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi
    clean_paths "Navegadores y apps web" "${paths[@]}"
}

# Identificador de la app dueña de un container: la carpeta puede llamarse con
# un UUID, y ahí el nombre real está en sus metadatos.
container_id() {
    local plist="$1/.com.apple.containermanagerd.metadata.plist" id
    if id="$(/usr/bin/plutil -extract MCMMetadataIdentifier raw \
        "$plist" 2>/dev/null)"; then
        printf '%s' "$id"
    else
        printf '%s' "${1##*/}"
    fi
}

# Solo el contenido de Library/Caches: el resto del container son datos.
clean_container_caches() {
    title "Cachés de apps con sandbox (Containers)"
    local dir id path paths=()
    local uuid='^[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$'
    for dir in "$CONTAINERS"/*; do
        [ ! -L "$dir/Data/Library/Caches" ] || continue
        id="$(container_id "$dir")"
        # Un UUID sin metadatos legibles puede ser de una app de macOS
        [[ "$id" != com.apple.* && ! "$id" =~ $uuid ]] || continue
        for path in "$dir/Data/Library/Caches"/*; do
            paths+=("$path")
        done
    done
    if [ "${#paths[@]}" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi
    clean_paths "Apps con sandbox" "${paths[@]}"
}

# En ~/.cache algunas herramientas guardan estado: solo se limpian las conocidas
clean_dev_caches() {
    title "Otras herramientas de desarrollo"
    clean_paths "Otras herramientas" \
        "$HOME/.bun/install/cache" "$HOME/.pyenv/cache" "$HOME/.nvm/.cache" \
        "$HOME/.cargo/registry/cache" "$HOME/.cargo/registry/src" \
        "$HOME/.cargo/git/checkouts" \
        "$HOME/.cache/deno" "$HOME/.cache/gh" "$HOME/.cache/go-build" \
        "$HOME/.cache/node" "$HOME/.cache/opencode" "$HOME/.cache/pip" \
        "$HOME/.cache/pre-commit"
}

clean_simulators() {
    title "Simuladores iOS no disponibles"
    if ! xcode-select -p > /dev/null 2>&1 \
        || ! xcrun --find simctl > /dev/null 2>&1; then
        note "Xcode no está instalado."
        return 0
    fi
    local list id total=0 count=0
    list="$(xcrun simctl list devices unavailable 2>/dev/null || true)"
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        count=$((count + 1))
        total=$((total + $(size_kb "$SIMULATORS/Devices/$id")))
    done < <(
        printf '%s\n' "$list" \
            | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' || true
    )
    if [ "$count" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi
    note "$count simuladores: $(human "$total")"
    clean_with "Simuladores no disponibles" "$total" \
        xcrun simctl delete unavailable
}

clean_homebrew() {
    title "Homebrew"
    if ! command -v brew > /dev/null 2>&1; then
        note "No está instalado."
        return 0
    fi
    # Sin NO_AUTOREMOVE, cleanup también desinstala dependencias huérfanas
    export HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_AUTO_UPDATE=1
    local output number unit
    output="$(brew cleanup -n 2>/dev/null < /dev/null || true)"
    if [ -z "$output" ]; then
        note "Nada para limpiar."
        return 0
    fi
    printf '%s\n' "$output" | sed 's/^/  /'
    read -r number unit < <(
        printf '%s\n' "$output" | sed -nE \
            's/.*free approximately ([0-9.]+) ?([KMGT]?B).*/\1 \2/p'
    ) || true
    clean_with "Homebrew" "$(to_kb "${number:-0}" "${unit:-KB}")" brew cleanup
}

# Los volúmenes y los contenedores no se tocan: pueden tener datos.
clean_docker() {
    title "Docker"
    if ! command -v docker > /dev/null 2>&1; then
        note "No está instalado."
        return 0
    fi
    if ! docker info > /dev/null 2>&1; then
        note "Docker no está corriendo: abrilo para revisarlo."
        return 0
    fi
    docker system df | sed 's/^/  /' || true
    note "Docker no suma al total: su disco virtual se achica aparte."
    [ "$APPLY" -eq 1 ] || return 0
    clean_with "Docker: caché de builds (sin medir)" 0 docker builder prune -f
    clean_with "Docker: imágenes sin tag (sin medir)" 0 docker image prune -f
}

clean_uv() {
    title "uv"
    if ! command -v uv > /dev/null 2>&1; then
        note "No está instalado."
        return 0
    fi
    local dir kb
    dir="$(uv cache dir 2>/dev/null || true)"
    if [ -z "$dir" ] || [ ! -d "$dir" ]; then
        note "Nada para limpiar."
        return 0
    fi
    kb="$(size_kb "$dir")"
    print_size "$kb" "$dir"
    # uv espera si otro proceso usa la caché: se corta a los 10 segundos
    export UV_LOCK_TIMEOUT=10
    clean_with "uv" "$kb" uv cache clean
}

clean_pnpm() {
    title "pnpm"
    clean_paths "pnpm" "$CACHES/pnpm"
    command -v pnpm > /dev/null 2>&1 || return 0
    note "El store se limpia con 'pnpm store prune', que no estima tamaño."
    [ "$APPLY" -eq 1 ] || return 0
    clean_with "pnpm: store (sin medir)" 0 pnpm store prune
}

clean_gradle_dists() {
    title "Gradle: versiones viejas del wrapper"
    local path name newest
    newest="$(
        for path in "$GRADLE_DISTS"/*/; do
            path="${path%/}"
            printf '%s\n' "${path##*/}"
        done | sort -V | tail -1
    )"
    if [ -z "$newest" ]; then
        note "Nada para limpiar."
        return 0
    fi
    note "Se conserva la más nueva:"
    print_size "$(size_kb "$GRADLE_DISTS/$newest")" "$GRADLE_DISTS/$newest"
    for path in "$GRADLE_DISTS"/*/; do
        path="${path%/}"
        name="${path##*/}"
        [ "$name" != "$newest" ] || continue
        clean_paths "$name" "$path"
    done
}

# LocalHistory guarda versiones de los archivos editados: no es caché.
clean_ides() {
    title "Android Studio y JetBrains: índices y cachés"
    local dir path paths=()
    for dir in "$CACHES/Google/AndroidStudio"* "$CACHES/JetBrains"/*; do
        if in_use "$dir"; then
            warn "El IDE está abierto, se saltea: ${dir##*/}"
            continue
        fi
        for path in "$dir"/*; do
            [ "${path##*/}" != "LocalHistory" ] || continue
            paths+=("$path")
        done
    done
    if [ "${#paths[@]}" -eq 0 ]; then
        note "Nada para limpiar."
        return 0
    fi
    clean_paths "Android Studio y JetBrains" "${paths[@]}"
}

# ── Categorías que solo se listan ────────────────────────
# list_dated <carpeta> <patrón>: tamaño y última modificación de cada entrada
list_dated() {
    local path epoch found=0
    if [ -d "$1" ] && ! ls "$1" > /dev/null 2>&1; then
        warn "Sin permiso para leer: ${1/#$HOME/~}"
        note "Se habilita en System Settings > Privacy & Security"
        note "> Full Disk Access, para la app de terminal."
        return 0
    fi
    while IFS= read -r path; do
        found=1
        epoch="$(
            find "$path" -maxdepth 1 -exec /usr/bin/stat -f %m {} + \
                2>/dev/null | sort -n | tail -1
        )" || true
        print_size "$(size_kb "$path")" "$path"
        [ -z "$epoch" ] \
            || note "              último uso: $(format_date "$epoch")"
    done < <(
        find "$1" -mindepth 1 -maxdepth 1 -type d -name "$2" 2>/dev/null \
            || true
    )
    [ "$found" -eq 1 ] || note "No hay."
}

list_only() {
    title "Emuladores de Android (solo lista)"
    list_dated "$AVDS" '*.avd'

    title "Backups de iPhone y iPad (solo lista)"
    list_dated "$BACKUPS" '*'

    title "Logs y Archives de Xcode (solo lista)"
    local path
    for path in "$HOME/Library/Logs" "$XCODE/Archives"; do
        [ -d "$path" ] || continue
        print_size "$(size_kb "$path")" "$path"
    done
}

# ── Programa principal ───────────────────────────────────
shopt -s nullglob

DF_BEFORE="$(df -h /)"
FREE_BEFORE="$(free_kb)"

if [ "$APPLY" -eq 1 ]; then
    printf '%s🧹 Borrando cachés (--dry para simular)%s\n' "$RED" "$NC"
else
    printf '%s🔍 SIMULACIÓN: no se borra nada%s\n' "$YELLOW" "$NC"
fi

refresh_open_files

clean_general_caches
clean_support_caches
clean_container_caches
title "Xcode: builds, símbolos de dispositivos y previews"
clean_paths "Xcode" "$XCODE/DerivedData" "$XCODE/DocumentationCache" \
    "$XCODE/UserData/Previews" "$XCODE"/*" DeviceSupport" \
    "$SIMULATORS/Caches"
clean_simulators
clean_homebrew
clean_docker
title "CocoaPods"
clean_paths "CocoaPods" "$CACHES/CocoaPods"
title "npm"
clean_paths "npm" "$HOME/.npm/_cacache" "$HOME/.npm/_npx"/* \
    "$HOME/.npm/_prebuilds" "$HOME/.npm/_logs"
title "yarn"
clean_paths "yarn" "$CACHES/Yarn"
clean_pnpm
title "pip"
clean_paths "pip" "$CACHES/pip"
clean_uv
clean_dev_caches
title "Gradle y Android (el próximo build baja las dependencias)"
clean_paths "Gradle y Android" "$HOME/.gradle/caches" \
    "$HOME/.gradle/daemon" "$HOME/.gradle/.tmp" \
    "$HOME/.android/cache" "$HOME/.android/build-cache"
clean_gradle_dists
clean_ides
list_only

title "Resumen"
if [ "${#SUMMARY[@]}" -gt 0 ]; then
    printf '  %s\n' "${SUMMARY[@]}"
fi
if [ "$APPLY" -eq 0 ]; then
    printf '  %sTotal estimado a liberar: %s%s\n' \
        "$BOLD" "$(human "$TOTAL_KB")" "$NC"
    printf '\n%s\n' "$DF_BEFORE"
    printf '\nPara borrar, corré %s sin --dry.\n' "${0##*/}"
else
    printf '  %sTamaño de lo borrado: %s%s\n' \
        "$BOLD" "$(human "$TOTAL_KB")" "$NC"
    printf '  %sEspacio libre ganado en disco: %s%s\n' \
        "$BOLD" "$(human "$(($(free_kb) - FREE_BEFORE))")" "$NC"
    note "Si el disco ganó menos, lo retienen los snapshots de Time Machine."
    printf '\nAntes:\n%s\n\nDespués:\n%s\n' "$DF_BEFORE" "$(df -h /)"
fi
