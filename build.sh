#!/bin/bash

# ==========================================
# ⚙️ Global Configuration
# ==========================================
DEVICE=${1:-"stone"}
ROM_CHOICE=${2:-1}
SERVER_MODE="${SERVER_MODE:-false}"
NO_UPLOAD_FLAG=false

for arg in "${@:3}"; do
    case "$arg" in
        --server|server)
            SERVER_MODE=true
            ;;
        --no-upload|no-upload|no)
            NO_UPLOAD_FLAG=true
            ;;
    esac
done

START_TIME=$(date +%s)
LOG_FILE="build_${DEVICE}_$(date +%Y%m%d_%H%M).log"
rm -f "/tmp/build_failed.lock"
rm -f "./out/siso_failed_commands.sh" "out/siso_failed_commands.sh" 2>/dev/null || true

export BUILD_USERNAME="mayuresh"
if [ "$SERVER_MODE" == "true" ]; then
    export BUILD_HOSTNAME="serverhive"
else
    export BUILD_HOSTNAME=$(hostname)
fi

# ==========================================
# 📝 Setup Full-Script Logging
# ==========================================
# Save original stdout/stderr to fd 3 and 4
exec 3>&1 4>&2
# Redirect all subsequent output to our log file via tee
exec 1> >(tee -a "$LOG_FILE") 2>&1

# 📱 Telegram Notification Setup
TELEGRAM_TOKEN="8801527482:AAECerxgqmP1Bj0T5aJVbqSOjAOa2OM-1RU"
TELEGRAM_CHAT_ID="-1003914151464"
KEYS_GH_PAT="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"
SCRIPTS_GH_PAT="${SCRIPTS_GH_PAT:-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}"
BUILD_TG_MSG_ID=""
BUILD_MONITOR_PID=""
# ==========================================

# Strict Execution: Abort on any failure
# (-E and pipefail added to ensure pipes trigger the trap correctly)
set -eE
set -o pipefail

# ==========================================
# 📨 Core Helper Functions & Error Trap
# ==========================================
send_tg_msg() {
    local MESSAGE="$1"
    curl -s -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendMessage" \
        -d "chat_id=${TELEGRAM_CHAT_ID}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        -d "text=${MESSAGE}" > /dev/null
}

send_tg_msg_get_id() {
    local MESSAGE="$1"
    local RES
    RES=$(curl -s --connect-timeout 5 --max-time 15 -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendMessage" \
        -d "chat_id=${TELEGRAM_CHAT_ID}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        -d "text=${MESSAGE}" || true)
    local mid=""
    if command -v jq &> /dev/null; then
        mid=$(echo "$RES" | jq -r '.result.message_id' 2>/dev/null || true)
    else
        mid=$(echo "$RES" | grep -o '"message_id":[0-9]*' | head -n 1 | cut -d: -f2 || true)
    fi
    [ "$mid" == "null" ] && mid=""
    echo "$mid"
}

edit_tg_msg() {
    local MSG_ID="$1"
    local MESSAGE="$2"
    [ -z "$MSG_ID" ] || [ "$MSG_ID" == "null" ] && return 0
    curl -s --connect-timeout 5 --max-time 10 -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/editMessageText" \
        -d "chat_id=${TELEGRAM_CHAT_ID}" \
        -d "message_id=${MSG_ID}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        -d "text=${MESSAGE}" > /dev/null 2>&1 || true
}

render_progress_bar() {
    local pct="${1%%%}"
    local int_pct="${pct%.*}"
    [ -z "$int_pct" ] && int_pct=0
    local width=10
    local filled=$((int_pct / 10))
    [ "$filled" -gt "$width" ] && filled=$width
    local empty=$((width - filled))
    local f_str=""
    local e_str=""
    for ((b=0; b<filled; b++)); do f_str+="■"; done
    for ((b=0; b<empty; b++)); do e_str+="□"; done
    echo "[${f_str}${e_str}] ${pct}%"
}

upload_file_with_progress() {
    local FILE_PATH="$1"
    local URL="$2"
    local DEST_NAME="$3"
    shift 3
    local EXTRA_ARGS=("$@")

    local FILE_NAME
    FILE_NAME=$(basename "$FILE_PATH")
    local FILE_SIZE
    FILE_SIZE=$(du -h "$FILE_PATH" 2>/dev/null | awk '{print $1}' || echo "Unknown")

    echo "⬆️ Uploading $FILE_NAME ($FILE_SIZE) to $DEST_NAME with progress..." >&2

    # Send initial progress message to Telegram
    local INIT_BAR
    INIT_BAR=$(render_progress_bar "0.0")
    local INIT_MSG="📤 <b>UPLOADING ROM...</b>%0A%0A"
    INIT_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
    INIT_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
    INIT_MSG+="• <b>Destination:</b> ${DEST_NAME}%0A"
    INIT_MSG+="• <b>File:</b> <code>${FILE_NAME}</code> (${FILE_SIZE})%0A"
    INIT_MSG+="• <b>Progress:</b> <code>${INIT_BAR}</code>%0A"
    INIT_MSG+="• <b>Status:</b> Uploading...</blockquote>"

    local TG_MSG_ID
    TG_MSG_ID=$(send_tg_msg_get_id "$INIT_MSG")

    local FIFO_DIR
    FIFO_DIR=$(mktemp -d)
    local FIFO="$FIFO_DIR/curl_progress"
    mkfifo "$FIFO"
    local RES_FILE="$FIFO_DIR/curl_response"

    # Background Telegram updater
    (
        local last_time=0
        local last_pct=""
        tr "\r" "\n" < "$FIFO" | while IFS= read -r line; do
            local pct
            pct=$(echo "$line" | grep -o "[0-9.]*%" | head -n 1 || true)
            if [ -n "$pct" ] && [ "$pct" != "$last_pct" ]; then
                last_pct="$pct"
                local now
                now=$(date +%s)
                local clean_pct="${pct%%%}"
                local int_pct="${clean_pct%.*}"
                [ -z "$int_pct" ] && int_pct=0

                # Throttle updates: every 3 seconds or at 100%
                if [ $((now - last_time)) -ge 3 ] || [ "$int_pct" -ge 100 ]; then
                    last_time=$now
                    local bar
                    bar=$(render_progress_bar "$clean_pct")
                    local status_text="Uploading..."
                    [ "$int_pct" -ge 100 ] && status_text="Processing on server..."

                    local CURR_MSG="📤 <b>UPLOADING ROM...</b>%0A%0A"
                    CURR_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
                    CURR_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
                    CURR_MSG+="• <b>Destination:</b> ${DEST_NAME}%0A"
                    CURR_MSG+="• <b>File:</b> <code>${FILE_NAME}</code> (${FILE_SIZE})%0A"
                    CURR_MSG+="• <b>Progress:</b> <code>${bar}</code>%0A"
                    CURR_MSG+="• <b>Status:</b> ${status_text}</blockquote>"

                    edit_tg_msg "$TG_MSG_ID" "$CURR_MSG"
                fi
            fi
        done
    ) &
    local UPDATER_PID=$!

    # Run curl with progress bar, teeing to terminal stderr and FIFO
    set +eE
    curl -# --retry 3 --connect-timeout 20 --max-time 1800 \
        "${EXTRA_ARGS[@]}" \
        -F "file=@${FILE_PATH}" \
        "$URL" 2> >(tee "$FIFO" >&2) > "$RES_FILE"
    local CURL_EXIT=$?
    set -eE

    wait "$UPDATER_PID" 2>/dev/null || true
    local RES
    RES=$(cat "$RES_FILE" 2>/dev/null || true)
    rm -rf "$FIFO_DIR"

    if [ $CURL_EXIT -eq 0 ] && [ -n "$TG_MSG_ID" ]; then
        local DONE_BAR
        DONE_BAR=$(render_progress_bar "100.0")
        local DONE_MSG="📤 <b>UPLOADING ROM...</b>%0A%0A"
        DONE_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        DONE_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        DONE_MSG+="• <b>Destination:</b> ${DEST_NAME}%0A"
        DONE_MSG+="• <b>File:</b> <code>${FILE_NAME}</code> (${FILE_SIZE})%0A"
        DONE_MSG+="• <b>Progress:</b> <code>${DONE_BAR}</code>%0A"
        DONE_MSG+="• <b>Status:</b> ✅ Upload complete! Finalizing links...</blockquote>"
        edit_tg_msg "$TG_MSG_ID" "$DONE_MSG"
    fi

    echo "$RES"
}

stop_build_progress_monitor() {
    if [ -n "$BUILD_MONITOR_PID" ]; then
        pkill -P "$BUILD_MONITOR_PID" 2>/dev/null || true
        kill "$BUILD_MONITOR_PID" 2>/dev/null || true
        wait "$BUILD_MONITOR_PID" 2>/dev/null || true
        BUILD_MONITOR_PID=""
    fi
}

start_build_progress_monitor() {
    [ -z "$BUILD_TG_MSG_ID" ] || [ "$BUILD_TG_MSG_ID" == "null" ] && return 0
    stop_build_progress_monitor

    (
        set +eE
        set +o pipefail
        local last_edit_time=0
        local last_pct=""
        local last_step=""

        while true; do
            sleep 5
            [ -f "$LOG_FILE" ] || continue

            local latest_match=""
            latest_match=$(tail -c 65536 "$LOG_FILE" 2>/dev/null | tr '\r' '\n' | sed -E 's/\x1b\[[0-9;?]*[a-zA-Z]//g' | grep -oE '\[?[[:space:]]*[0-9]+%[[:space:]]+[0-9]+/[0-9]+([^0-9/]|$)|\[[[:space:]]*[0-9]+%\]|\[[0-9]+/[0-9]+([[:space:]]|\])' | tail -n 1 || true)

            local pct=""
            local step=""
            if [ -n "$latest_match" ]; then
                if [[ "$latest_match" =~ ([0-9]+)%[[:space:]]+([0-9]+)/([0-9]+) ]]; then
                    pct="${BASH_REMATCH[1]}"
                    step="${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
                elif [[ "$latest_match" =~ ([0-9]+)% ]]; then
                    pct="${BASH_REMATCH[1]}"
                elif [[ "$latest_match" =~ ([0-9]+)/([0-9]+) ]]; then
                    local cur="${BASH_REMATCH[1]}"
                    local tot="${BASH_REMATCH[2]}"
                    if [ "$tot" -gt 0 ]; then
                        pct=$((cur * 100 / tot))
                        step="${cur}/${tot}"
                    fi
                fi
            fi

            local use_pct="${pct:-$last_pct}"
            local use_step="${step:-$last_step}"
            if [ -n "$use_pct" ]; then
                local now
                now=$(date +%s)
                if { [ -n "$pct" ] && { [ "$pct" != "$last_pct" ] || [ "$step" != "$last_step" ]; }; } || \
                   [ $((now - last_edit_time)) -ge 60 ]; then
                    last_edit_time=$now
                    last_pct="$use_pct"
                    last_step="$use_step"

                    local bar
                    bar=$(render_progress_bar "$use_pct")
                    local step_info=""
                    [ -n "$use_step" ] && step_info=" (${use_step})"

                    local elapsed=$(((now - START_TIME) / 60))
                    local elapsed_str="${elapsed}m"
                    if [ "$elapsed" -ge 60 ]; then
                        elapsed_str="$((elapsed / 60))h $((elapsed % 60))m"
                    fi

                    local MSG="🔨 <b>BUILDING ROM...</b>%0A%0A"
                    MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
                    MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
                    MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
                    MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
                    MSG+="• <b>Progress:</b> <code>${bar}${step_info}</code>%0A"
                    MSG+="• <b>Elapsed:</b> ${elapsed_str}%0A"
                    MSG+="• <b>Status:</b> Compiling...</blockquote>"

                    edit_tg_msg "$BUILD_TG_MSG_ID" "$MSG"
                fi
            fi
        done
    ) >/dev/null 2>&1 &
    BUILD_MONITOR_PID=$!
}

# Sets caller's SUDO_CMD (declare `local SUDO_CMD=""` in caller).
# Pass "--no-prompt" to disallow interactive sudo prompts (e.g. inside handle_error).
have_priv() {
    [ "$(id -u)" -eq 0 ] && { SUDO_CMD=""; return 0; }
    command -v sudo &> /dev/null || return 1
    if [ "${SERVER_MODE:-false}" == "true" ] || [ "${1:-}" == "--no-prompt" ]; then
        sudo -n true 2>/dev/null && { SUDO_CMD="sudo -n"; return 0; }
        return 1
    fi
    SUDO_CMD="sudo"; return 0
}

add_local_bin_to_path() {
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) export PATH="$PATH:$HOME/.local/bin" ;;
    esac
}

ensure_jq() {
    local PRIV_FLAG="${1:-}"
    [ -x "$HOME/.local/bin/jq" ] && add_local_bin_to_path
    if command -v jq &> /dev/null || [ "${JQ_INSTALL_TRIED:-0}" -eq 1 ]; then
        return 0
    fi
    JQ_INSTALL_TRIED=1

    local SUDO_CMD=""
    if have_priv "$PRIV_FLAG"; then
        if command -v apt-get &> /dev/null; then
            $SUDO_CMD apt-get update -y > /dev/null 2>&1 || true
            $SUDO_CMD apt-get install -y jq > /dev/null 2>&1 || true
        elif command -v dnf &> /dev/null; then
            $SUDO_CMD dnf install -y jq > /dev/null 2>&1 || true
        elif command -v pacman &> /dev/null; then
            $SUDO_CMD pacman -S --noconfirm --needed jq > /dev/null 2>&1 || true
        fi
    fi

    if ! command -v jq &> /dev/null && command -v curl &> /dev/null; then
        local ARCH ASSET EXPECTED_SHA URL TMP_JQ
        ARCH=$(uname -m)
        case "$ARCH" in
            x86_64)
                ASSET="jq-linux-amd64"
                EXPECTED_SHA="5942c9b0934e510ee61eb3e30273f1b3fe2590df93933a93d7c58b81d19c8ff5"
                ;;
            aarch64|arm64)
                ASSET="jq-linux-arm64"
                EXPECTED_SHA="4dd2d8a0661df0b22f1bb9a1f9830f06b6f3b8f7d91211a1ef5d7c4f06a8b4a5"
                ;;
            *)
                return 0
                ;;
        esac

        URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/${ASSET}"
        mkdir -p "$HOME/.local/bin" 2>/dev/null || return 0
        TMP_JQ=$(mktemp "$HOME/.local/bin/.jq.XXXXXX" 2>/dev/null) || return 0
        if curl -fsSL --connect-timeout 10 --max-time 60 "$URL" -o "$TMP_JQ" \
           && echo "${EXPECTED_SHA}  ${TMP_JQ}" | sha256sum -c - &> /dev/null \
           && chmod +x "$TMP_JQ" \
           && "$TMP_JQ" --version &> /dev/null; then
            mv "$TMP_JQ" "$HOME/.local/bin/jq" 2>/dev/null || { rm -f "$TMP_JQ"; return 0; }
            add_local_bin_to_path
        else
            rm -f "$TMP_JQ"
        fi
    fi
    return 0
}

handle_error() {
    trap - ERR # Disable trap to prevent infinite loops
    set +eE    # 🛑 CRITICAL: Turn off strict mode inside the handler
    set +o pipefail # 🛑 Turn off pipefail so network errors don't kill the handler
    local FAILED_LINE="$1"

    # Stop live compilation progress monitor if active
    stop_build_progress_monitor

    # Restore standard output/error to safely terminate the background logger
    exec 1>&3 2>&4
    sleep 1 # Ensure tee finishes writing buffers to disk

    # Prevent duplicate error notifications from subshell inheritance
    if [ -f "/tmp/build_failed.lock" ]; then
        exit 1
    fi
    touch "/tmp/build_failed.lock"

    echo "❌ CRITICAL: Build failed on line $FAILED_LINE!"

    local LOG_LINK=""
    local SISO_LINK=""

    # Ensure jq is installed (never block on interactive sudo inside error handler)
    ensure_jq --no-prompt

    local SERVER=""
    if command -v jq &> /dev/null; then
        SERVER=$(curl -s --connect-timeout 5 https://api.gofile.io/servers | jq -r '.data.servers[0].name' 2>/dev/null || true)
    fi

    # Try to upload the log file if it exists
    if [ -n "$LOG_FILE" ] && [ -f "$LOG_FILE" ]; then
        if command -v gzip &> /dev/null && [[ "$LOG_FILE" != *.gz ]]; then
            echo "🗜️ Compressing crash log..."
            gzip -9 "$LOG_FILE"
            LOG_FILE="${LOG_FILE}.gz"
        fi
        echo "☁️ Attempting to upload error log to Gofile..."

        if command -v jq &> /dev/null; then
            local UPLOADED_TO_GOFILE="false"

            if [ -n "$SERVER" ] && [ "$SERVER" != "null" ]; then
                local UPLOAD_RES=$(curl -s -F "file=@${LOG_FILE}" "https://${SERVER}.gofile.io/contents/uploadfile")
                local STATUS=$(echo "$UPLOAD_RES" | jq -r '.status' 2>/dev/null || true)
                if [ "$STATUS" == "ok" ]; then
                    LOG_LINK=$(echo "$UPLOAD_RES" | jq -r '.data.downloadPage' 2>/dev/null || true)
                    echo "✅ Error log uploaded successfully to Gofile!"
                    UPLOADED_TO_GOFILE="true"
                fi
            fi

            if [ "$UPLOADED_TO_GOFILE" == "false" ]; then
                echo "⚠️ Gofile API unavailable or upload failed. Falling back to Pixeldrain for error log..."
                local PIXELDRAIN_API_KEY="89f5f646-bd8e-4210-826e-33f69930e0f7"
                local UPLOAD_RES=$(curl -s -u ":$PIXELDRAIN_API_KEY" -F "file=@${LOG_FILE}" "https://pixeldrain.com/api/file")
                local SUCCESS=$(echo "$UPLOAD_RES" | jq -r '.success' 2>/dev/null || true)
                if [ "$SUCCESS" == "true" ]; then
                    local FILE_ID=$(echo "$UPLOAD_RES" | jq -r '.id' 2>/dev/null || true)
                    LOG_LINK="https://pixeldrain.com/u/$FILE_ID"
                    echo "✅ Error log uploaded successfully to Pixeldrain!"
                fi
            fi
        fi
    fi

    # Android 17: Upload siso_failed_commands.sh if present
    local SISO_FAILED_FILE="./out/siso_failed_commands.sh"
    if [ ! -f "$SISO_FAILED_FILE" ] && [ -f "out/siso_failed_commands.sh" ]; then
        SISO_FAILED_FILE="out/siso_failed_commands.sh"
    fi

    if [ -f "$SISO_FAILED_FILE" ]; then
        echo "☁️ Attempting to upload $SISO_FAILED_FILE to Gofile..."
        if command -v jq &> /dev/null; then
            local UPLOADED_SISO_TO_GOFILE="false"

            if [ -n "$SERVER" ] && [ "$SERVER" != "null" ]; then
                local UPLOAD_RES=$(curl -s --connect-timeout 10 --max-time 120 -F "file=@${SISO_FAILED_FILE}" "https://${SERVER}.gofile.io/contents/uploadfile")
                local STATUS=$(echo "$UPLOAD_RES" | jq -r '.status' 2>/dev/null || true)
                if [ "$STATUS" == "ok" ]; then
                    local DL_PAGE=$(echo "$UPLOAD_RES" | jq -r '.data.downloadPage' 2>/dev/null || true)
                    if [ -n "$DL_PAGE" ] && [ "$DL_PAGE" != "null" ]; then
                        SISO_LINK="$DL_PAGE"
                        echo "✅ siso_failed_commands.sh uploaded successfully to Gofile!"
                        UPLOADED_SISO_TO_GOFILE="true"
                    fi
                fi
            fi

            if [ "$UPLOADED_SISO_TO_GOFILE" == "false" ]; then
                echo "⚠️ Gofile API unavailable or upload failed. Falling back to Pixeldrain for siso_failed_commands.sh..."
                local PIXELDRAIN_API_KEY="89f5f646-bd8e-4210-826e-33f69930e0f7"
                local UPLOAD_RES=$(curl -s --connect-timeout 10 --max-time 120 -u ":$PIXELDRAIN_API_KEY" -F "file=@${SISO_FAILED_FILE}" "https://pixeldrain.com/api/file")
                local SUCCESS=$(echo "$UPLOAD_RES" | jq -r '.success' 2>/dev/null || true)
                if [ "$SUCCESS" == "true" ]; then
                    local FILE_ID=$(echo "$UPLOAD_RES" | jq -r '.id' 2>/dev/null || true)
                    if [ -n "$FILE_ID" ] && [ "$FILE_ID" != "null" ]; then
                        SISO_LINK="https://pixeldrain.com/u/$FILE_ID"
                        echo "✅ siso_failed_commands.sh uploaded successfully to Pixeldrain!"
                    fi
                fi
            fi
        fi
    fi

    local END_TIME=$(date +%s)
    local ELAPSED_MINUTES=$(((END_TIME - START_TIME) / 60))
    local ELAPSED_HOURS=$((ELAPSED_MINUTES / 60))
    local REM_MINUTES=$((ELAPSED_MINUTES % 60))

    local DISPLAY_TIME="${ELAPSED_MINUTES}m"
    if [ "$ELAPSED_HOURS" -gt 0 ]; then
        DISPLAY_TIME="${ELAPSED_HOURS}h ${REM_MINUTES}m"
    fi

    local DISPLAY_ROM="${ROM_NAME:-Unknown}"
    local DISPLAY_ANDROID="${ANDROID_VERSION:-Unknown}"

    local FAIL_MSG="❌ <b>BUILD FAILED</b>%0A%0A"
    FAIL_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
    FAIL_MSG+="• <b>ROM:</b> ${DISPLAY_ROM}%0A"
    FAIL_MSG+="• <b>Android:</b> ${DISPLAY_ANDROID}%0A"
    FAIL_MSG+="• <b>Time:</b> ${DISPLAY_TIME}%0A"
    FAIL_MSG+="• <b>Error:</b> Line ${FAILED_LINE}"

    if [ -n "$LOG_LINK" ]; then
        FAIL_MSG="${FAIL_MSG}%0A• <b>Crash Log:</b> <a href=\"${LOG_LINK}\">View Crash Log</a>"
    else
        FAIL_MSG="${FAIL_MSG}%0A• <b>Crash Log:</b> Check Console Logs"
    fi

    if [ -n "$SISO_LINK" ]; then
        FAIL_MSG="${FAIL_MSG}%0A• <b>Failed Commands:</b> <a href=\"${SISO_LINK}\">View siso_failed_commands.sh</a>"
    fi
    FAIL_MSG="${FAIL_MSG}</blockquote>"

    send_tg_msg "$FAIL_MSG"
    
    if [ -f "$LOG_FILE" ]; then
        echo "🧹 Deleting error log $LOG_FILE to save space..."
        rm -f "$LOG_FILE"
    fi
    
    exit 1
}

# Set the trap! If any command fails, run handle_error and pass the line number
trap 'handle_error $LINENO' ERR

# ==========================================
# 🔀 The Switchboard (Define your ROMs here)
# ==========================================
echo "=========================================="
echo "🔍 Analyzing Build Request..."
echo "=========================================="
MANUAL_REMOVALS=()
MANUAL_GIT_CLONES=()
CUSTOM_REPOS=()
KEYS_REPO=""
KEYS_DIR=""
USE_KEYS_SCRIPT="false"
BUILD_TARGET=""

case "$DEVICE" in
    "stone")
        DEVICE_NAME="Redmi Note 12 5G / Poco X5 5G (stone)"
        case "$ROM_CHOICE" in
            1)
                ROM_NAME="LineageOS 24.0"
                ANDROID_VERSION="17"
                ROM_VERSION="24.0"
                GH_REPO="mayuresh-releases/LineageOS_stone"

                REPO_INIT_URL="https://github.com/lineage-24-stone/android.git"
                REPO_INIT_BRANCH="lineage-24.0"
                USE_LOCAL_MANIFEST="true"
                LOCAL_MANIFEST_BRANCH="lineage-17"
                BUILD_TARGET="lineage_stone-cp2a-userdebug"
                BUILD_COMMAND="m bacon"
                KEYS_REPO="https://github.com/mayuresh2543/vendor_lineage-priv_keys"
                KEYS_DIR="vendor/lineage-priv/keys"
                ;;

            2)
                ROM_NAME="LineageOS 22.2"
                ANDROID_VERSION="15"
                ROM_VERSION="22.2"
                GH_REPO="mayuresh-releases/LineageOS_stone"

                REPO_INIT_URL="https://github.com/LineageOS/android.git"
                REPO_INIT_BRANCH="lineage-22.2"
                USE_LOCAL_MANIFEST="true"
                LOCAL_MANIFEST_BRANCH="lineage-15"
                BUILD_TARGET="lineage_stone-bp1a-userdebug"
                BUILD_COMMAND="m bacon"
                KEYS_REPO="https://github.com/mayuresh2543/vendor_lineage-priv_keys"
                KEYS_DIR="vendor/lineage-priv/keys"

                MANUAL_GIT_CLONES=(
                    "https://github.com/LineageOS/android_external_google-fonts_google-sans-flex.git -b lineage-23.2 external/google-fonts/google-sans-flex"
                )

                BASE_URL="https://github.com/lineage-22-2-stone"
                CUSTOM_REPOS=(
                    "packages/apps/Settings|lineage_a15_packages_apps_Settings"
                    "packages/apps/Trebuchet|lineage_a15_packages_apps_Trebuchet"
                    "frameworks/native|lineage_a15_frameworks_native"
                    "frameworks/base|lineage_a15_frameworks_base"
                    "bionic|lineage_a15_bionic"
                    "art|lineage_a15_art"
                    "build/soong|lineage_a15_build_soong"
                    "frameworks/libs/systemui|lineage_a15_frameworks_libs_systemui"
                    "hardware/lineage/interfaces|lineage_a15_hardware_lineage_interfaces"
                    "vendor/lineage|lineage_a15_vendor_lineage"
                    "packages/overlays/Lineage|lineage_a15_packages_overlays_Lineage"
                )
                ;;

            3)
                ROM_NAME="Infinity-X"
                ANDROID_VERSION="17"
                GH_REPO="mayuresh-releases/Infinity-X_stone"

                REPO_INIT_URL="https://github.com/projectinfinity-X/manifest"
                REPO_INIT_BRANCH="17"
                USE_LOCAL_MANIFEST="false"
                LOCAL_MANIFEST_BRANCH=""
                BUILD_TARGET="infinity_stone-userdebug"
                BUILD_COMMAND="m bacon"
                KEYS_DIR="vendor/infinity-priv/keys"
                USE_KEYS_SCRIPT="true"

                MANUAL_GIT_CLONES=(
                    "https://github.com/mayuresh2543/device_xiaomi_stone.git -b infinity-17 device/xiaomi/stone"
                    "https://github.com/mayuresh2543/vendor_xiaomi_stone.git vendor/xiaomi/stone"
                    "https://github.com/mayuresh2543/kernel_xiaomi_stone.git kernel/xiaomi/stone"
                    "https://github.com/LineageOS/android_hardware_xiaomi.git -b lineage-24.0 hardware/xiaomi"
                    "https://github.com/mayuresh-sources/packages_apps_ViPER4AndroidFX.git packages/apps/ViPER4AndroidFX"
                    "https://github.com/mayuresh-sources/hardware_dolby.git hardware/dolby"
                )
                ;;

            4)
                ROM_NAME="YAAP 17"
                ANDROID_VERSION="17"
                GH_REPO="mayuresh-releases/YAAP_stone"

                REPO_INIT_URL="https://github.com/yaap/manifest.git"
                REPO_INIT_BRANCH="seventeen"
                USE_LOCAL_MANIFEST="true"
                LOCAL_MANIFEST_BRANCH="yaap-17"
                BUILD_TARGET="yaap_stone-userdebug"
                BUILD_COMMAND="m yaap"
                KEYS_REPO="https://github.com/mayuresh2543/vendor_yaap_signing_keys"
                KEYS_DIR="vendor/yaap/signing/keys"

                BASE_URL="https://github.com/yaap-17-stone"
                CUSTOM_REPOS=(
                    "build/soong|build_soong"
                    "frameworks/native|frameworks_native"
                    "packages/apps/Launcher3|packages_apps_Launcher3"
                )
                ;;

            *)
                echo "❌ Invalid ROM choice for stone! Use 1 (LOS 24), 2 (LOS 22.2), 3 (Infinity-X), or 4 (YAAP 17)."
                handle_error $LINENO
                ;;
        esac
        ;;

    "spes")
        DEVICE_NAME="Redmi Note 11 (spes)"
        case "$ROM_CHOICE" in
            1)
                ROM_NAME="LineageOS 20"
                ANDROID_VERSION="13"
                ROM_VERSION="20.0"
                GH_REPO="mayuresh-releases/LineageOS_spes"

                REPO_INIT_URL="https://github.com/lineage-20-spes/android.git"
                REPO_INIT_BRANCH="lineage-20.0"
                USE_LOCAL_MANIFEST="true"
                LOCAL_MANIFEST_BRANCH="spes-13"
                BUILD_TARGET="lineage_spes-userdebug"
                BUILD_COMMAND="m bacon"
                KEYS_REPO="https://github.com/mayuresh2543/vendor_priv-keys_keys"
                KEYS_DIR="vendor/priv-keys/keys"

                MANUAL_REMOVALS=(
                    "hardware/google/pixel/kernel_headers/Android.bp"
                    "hardware/lineage/compat/Android.bp"
                )
                ;;

            *)
                echo "❌ Invalid ROM choice for spes! (Only LineageOS is supported)"
                handle_error $LINENO
                ;;
        esac
        ;;

    "sweet")
        DEVICE_NAME="Redmi Note 10 Pro (sweet)"
        case "$ROM_CHOICE" in
            1)
                ROM_NAME="LineageOS 24.0"
                ANDROID_VERSION="17"
                ROM_VERSION="24.0"
                GH_REPO="mayuresh-releases/LineageOS_sweet"

                REPO_INIT_URL="https://github.com/lineage-24-stone/android.git"
                REPO_INIT_BRANCH="lineage-24.0"
                USE_LOCAL_MANIFEST="true"
                LOCAL_MANIFEST_BRANCH="sweet-17"
                BUILD_TARGET="lineage_sweet-cp2a-eng"
                BUILD_COMMAND="m bacon"
                KEYS_REPO="https://github.com/mayuresh2543/vendor_lineage-priv_keys"
                KEYS_DIR="vendor/lineage-priv/keys"
                ;;

            *)
                echo "❌ Invalid ROM choice for sweet! (Only LineageOS 24.0 is supported)"
                handle_error $LINENO
                ;;
        esac
        ;;

    *)
        echo "❌ Invalid Device! Use 'stone', 'spes', or 'sweet'."
        handle_error $LINENO
        ;;
esac

echo "✅ Selected Device: $DEVICE"
echo "✅ Selected ROM: $ROM_NAME"
echo "✅ Android Version: ${ANDROID_VERSION:-Unknown}"

# ==========================================
# 🛠️ Modular Execution Functions
# ==========================================

send_start_notification() {
    echo "📱 Sending 'Build Started' notification..."
    START_MSG="⏳ <b>BUILD STARTED</b>%0A%0A"
    START_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
    START_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
    START_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
    START_MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
    START_MSG+="• <b>Status:</b> Initializing environment...</blockquote>"
    BUILD_TG_MSG_ID=$(send_tg_msg_get_id "$START_MSG")
}

sync_repositories() {
    echo "=========================================="
    echo "🚀 Starting Build Environment Setup"
    echo "=========================================="

    if [ -n "$BUILD_TG_MSG_ID" ]; then
        local SYNC_MSG="⏳ <b>SYNCING REPOSITORIES...</b>%0A%0A"
        SYNC_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        SYNC_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        SYNC_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
        SYNC_MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
        SYNC_MSG+="• <b>Status:</b> Initializing repo & sync...</blockquote>"
        edit_tg_msg "$BUILD_TG_MSG_ID" "$SYNC_MSG"
    fi

    # 1. Cleanup & Base Sync
    repo init -u "$REPO_INIT_URL" -b "$REPO_INIT_BRANCH" --git-lfs --depth=1 --manifest-depth=1 -c -p linux -g "default,-darwin" --no-clone-bundle --no-repo-verify

    # Handle Local Manifests based on ROM choice
    rm -rf .repo/local_manifests/
    if [ "$USE_LOCAL_MANIFEST" == "true" ]; then
        echo "📄 Cloning local manifests..."
        git clone --depth=1 -b "$LOCAL_MANIFEST_BRANCH" https://github.com/Mayuresh2543/local_manifests.git .repo/local_manifests
    else
        echo "⏭️ Skipping local manifests (Not supported by $ROM_NAME)."
    fi

    # Remove previously git-cloned custom/manual directories before repo sync
    # so repo doesn't fail with "unsupported checkout state" on standalone .git dirs.
    for clone_args in "${MANUAL_GIT_CLONES[@]}"; do
        TARGET_DIR="${clone_args##* }"
        if [ -d "$TARGET_DIR/.git" ] && [ ! -L "$TARGET_DIR/.git" ]; then
            echo "🧹 Removing standalone git repo $TARGET_DIR before repo sync..."
            rm -rf "$TARGET_DIR"
        fi
    done
    for repo_info in "${CUSTOM_REPOS[@]}"; do
        DIR="${repo_info%%|*}"
        if [ -d "$DIR/.git" ] && [ ! -L "$DIR/.git" ]; then
            echo "🧹 Removing standalone git repo $DIR before repo sync..."
            rm -rf "$DIR"
        fi
    done

    echo "🚀 Running repo sync..."
    for i in {1..3}; do
        repo sync -c --no-clone-bundle --no-tags --optimized-fetch --prune --force-sync --force-remove-dirty --no-use-superproject --retry-fetches=3 --no-repo-verify && break || {
            if [ $i -eq 3 ]; then
                echo "❌ Repo sync failed after 3 attempts."
                handle_error $LINENO
            fi
            echo "⚠️ repo sync failed, retrying in 30 seconds... ($i/3)"
            sleep 30
        }
    done

    # 1.4 Execute Manual Removals (If any are defined)
    if [ ${#MANUAL_REMOVALS[@]} -gt 0 ]; then
        echo "=========================================="
        echo "🧹 Executing Manual Conflict Removals..."
        for rm_target in "${MANUAL_REMOVALS[@]}"; do
            echo "🗑️ Removing $rm_target..."
            rm -rf "$rm_target"
        done
    fi

    # 1.5 Execute Manual Git Clones (If any are defined)
    if [ ${#MANUAL_GIT_CLONES[@]} -gt 0 ]; then
        echo "=========================================="
        echo "⬇️ Executing Manual Git Clones in parallel..."
        CLONE_PIDS=()
        for clone_args in "${MANUAL_GIT_CLONES[@]}"; do
            TARGET_DIR=$(echo "$clone_args" | awk '{print $NF}')
            echo "🗑️ Removing $TARGET_DIR to prepare for clean clone..."
            rm -rf "$TARGET_DIR"
            
            # Execute unquoted clone_args to allow bash word splitting for URL, -b branch, and TARGET
            GIT_TERMINAL_PROMPT=0 git clone --depth=1 $clone_args &
            CLONE_PIDS+=($!)
        done
        wait "${CLONE_PIDS[@]}" # Wait for all manual clones to finish
    fi

    # 2. Parallel Custom Source Sync
    if [ ${#CUSTOM_REPOS[@]} -gt 0 ]; then
        echo "=========================================="
        echo "Syncing custom repositories in parallel for $ROM_NAME..."

        CUSTOM_CLONE_PIDS=()
        for repo_info in "${CUSTOM_REPOS[@]}"; do
            DIR="${repo_info%%|*}"
            REPO_NAME="${repo_info##*|}"

            rm -rf "$DIR"
            GIT_TERMINAL_PROMPT=0 git clone "$BASE_URL/$REPO_NAME.git" --depth=1 "$DIR" &
            CUSTOM_CLONE_PIDS+=($!)
        done
        wait "${CUSTOM_CLONE_PIDS[@]}" # Wait for all background tasks to finish
        echo "✅ Custom sources synced."
    else
        echo "⏭️ No custom repos defined for $ROM_NAME. Skipping parallel sync."
    fi

    # 2.2 Clone Signing Keys (If defined)
    if [ "$USE_KEYS_SCRIPT" == "true" ]; then
        local KEYS_SCRIPT=""
        if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
            local SCRIPT_DIR
            SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
            [ -f "$SCRIPT_DIR/keys.sh" ] && KEYS_SCRIPT="$SCRIPT_DIR/keys.sh"
        fi

        echo "=========================================="
        echo "🔑 Running keys.sh to clone signing keys into $KEYS_DIR..."
        if [ -n "$KEYS_SCRIPT" ]; then
            KEYS_GH_PAT="$KEYS_GH_PAT" bash "$KEYS_SCRIPT" "$KEYS_DIR" || handle_error $LINENO
        else
            local TMP_KEYS_SCRIPT
            TMP_KEYS_SCRIPT=$(mktemp)
            local SCRIPTS_TOKEN="${SCRIPTS_GH_PAT:-${GH_TOKEN:-}}"
            local CURL_AUTH_ARGS=()
            if [ -n "$SCRIPTS_TOKEN" ]; then
                CURL_AUTH_ARGS=(-H "Authorization: Bearer $SCRIPTS_TOKEN")
            fi
            if ! curl -fsSL "${CURL_AUTH_ARGS[@]}" "https://raw.githubusercontent.com/mayuresh2543/Scripts/main/keys.sh" -o "$TMP_KEYS_SCRIPT"; then
                rm -f "$TMP_KEYS_SCRIPT"
                echo "❌ Failed to download keys.sh."
                handle_error $LINENO
            fi
            KEYS_GH_PAT="$KEYS_GH_PAT" bash "$TMP_KEYS_SCRIPT" "$KEYS_DIR" || {
                rm -f "$TMP_KEYS_SCRIPT"
                handle_error $LINENO
            }
            rm -f "$TMP_KEYS_SCRIPT"
        fi
        echo "✅ Signing keys ready at $KEYS_DIR."
    elif [ -n "$KEYS_REPO" ] && [ -n "$KEYS_DIR" ]; then
        echo "=========================================="
        echo "🔑 Cloning signing keys into $KEYS_DIR..."
        rm -rf "$KEYS_DIR"
        mkdir -p "$(dirname "$KEYS_DIR")"
        local AUTH_KEYS_URL="${KEYS_REPO/https:\/\/github.com\//https:\/\/x-access-token:${KEYS_GH_PAT}@github.com\/}"
        if ! GIT_TERMINAL_PROMPT=0 git clone --depth=1 "$AUTH_KEYS_URL" "$KEYS_DIR"; then
            echo "❌ Failed to clone signing keys into $KEYS_DIR."
            handle_error $LINENO
        fi
        git -C "$KEYS_DIR" remote set-url origin "$KEYS_REPO" 2>/dev/null || true
        echo "✅ Signing keys ready at $KEYS_DIR."
    fi

    # 2.5 Ensure Clang r639965 is present for kernel build (stone, spes & sweet)
    if [ "$DEVICE" == "stone" ] || [ "$DEVICE" == "spes" ] || [ "$DEVICE" == "sweet" ]; then
        CLANG_TARGET_DIR="prebuilts/clang/host/linux-x86/clang-r639965"
        if [ ! -d "$CLANG_TARGET_DIR" ] || [ ! -x "$CLANG_TARGET_DIR/bin/clang" ]; then
            echo "=========================================="
            echo "📥 Fetching Clang r639965 for kernel build..."
            rm -rf "$CLANG_TARGET_DIR"
            mkdir -p "$CLANG_TARGET_DIR"

            CLANG_URL="https://github.com/bachnxuan/aosp_clang_mirror/releases/download/clang-r639965-17033917/clang-r639965.tar.gz"
            echo "⬇️ Downloading from $CLANG_URL..."
            wget -q "$CLANG_URL" -O /tmp/clang-download.tar.gz
            tar -xf /tmp/clang-download.tar.gz -C "$CLANG_TARGET_DIR"
            rm -f /tmp/clang-download.tar.gz

            # Flatten nested folder if tarball unpacked into a subfolder
            if [ ! -f "$CLANG_TARGET_DIR/bin/clang" ]; then
                NESTED_DIR=$(find "$CLANG_TARGET_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)
                if [ -n "$NESTED_DIR" ] && [ -f "$NESTED_DIR/bin/clang" ]; then
                    shopt -s dotglob 2>/dev/null || true
                    mv "$NESTED_DIR"/* "$CLANG_TARGET_DIR"/ 2>/dev/null || true
                    shopt -u dotglob 2>/dev/null || true
                    rm -rf "$NESTED_DIR"
                fi
            fi

            chmod -R +x "$CLANG_TARGET_DIR/bin" 2>/dev/null || true

            if [ -x "$CLANG_TARGET_DIR/bin/clang" ]; then
                set +eE
                CLANG_VER=$("$CLANG_TARGET_DIR/bin/clang" --version 2>/dev/null | head -n 1 || echo "r639965")
                set -eE
                echo "✅ Clang ready at $CLANG_TARGET_DIR ($CLANG_VER)"
            else
                echo "⚠️ Clang binary was not found in $CLANG_TARGET_DIR/bin/clang after extraction."
            fi
        else
            echo "✅ Clang r639965 already present in tree."
        fi
    fi

    # 3. Post-Sync Fixes for YAAP
    if [[ "$ROM_NAME" == *"YAAP"* ]]; then
        echo "🔧 Fixing genfscon /class/typec conflict for YAAP..."
        find device/qcom/sepolicy_vndr -name "genfs_contexts" -exec sed -i '/genfscon sysfs \/class\/typec/d' {} + 2>/dev/null || true
    fi

    # 3. Post-Sync Fixes for Android 13 (spes only)
    if [ "$DEVICE" == "spes" ]; then
        echo "🔧 Fixing unrecognized Soong properties for Android 13..."
        find packages/apps/ViPER4AndroidFX vendor/bcr -name "Android.bp" -exec sed -i '/preprocessed:/d' {} + 2>/dev/null || true
    fi

    if [ -n "$BUILD_TG_MSG_ID" ]; then
        local PREP_MSG="⏳ <b>PREPARING BUILD...</b>%0A%0A"
        PREP_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        PREP_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        PREP_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
        PREP_MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
        PREP_MSG+="• <b>Status:</b> Setting up build environment & dependencies...</blockquote>"
        edit_tg_msg "$BUILD_TG_MSG_ID" "$PREP_MSG"
    fi
}

system_has_ncurses5() {
    (ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null) | grep -q 'libncurses\.so\.5' || \
    [ -n "$(find /usr/lib64 /lib64 /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu /usr/lib /lib -maxdepth 2 -name "libncurses.so.5*" -print -quit 2>/dev/null)" ]
}

has_ncurses5() {
    local compat_dir="$1"
    local compat_hit=""
    # Note: ldconfig -p does not index $compat_dir; the find check covers user-space compat symlinks.
    # [ -e ... ] ensures a dangling symlink in $compat_dir is not treated as present.
    compat_hit=$(find "$compat_dir" -maxdepth 2 -name "libncurses.so.5*" -print -quit 2>/dev/null)
    system_has_ncurses5 || { [ -n "$compat_hit" ] && [ -e "$compat_hit" ]; }
}

ensure_ncurses5() {
    local LOCAL_NCURSES_DIR="$HOME/.local/lib/ncurses5-compat"
    local SUDO_CMD=""
    local CAN_PRIV=false
    if have_priv; then
        CAN_PRIV=true
    fi

    if ! has_ncurses5 "$LOCAL_NCURSES_DIR" && [ "$CAN_PRIV" == "true" ]; then
        echo "📦 Checking legacy libncurses5 dependencies..."
        if command -v apt-get &> /dev/null; then
            echo "📦 Attempting install via apt-get..."
            $SUDO_CMD apt-get update -y || true
            $SUDO_CMD apt-get install -y libncurses5 libtinfo5 || true
        elif command -v dnf &> /dev/null; then
            echo "📦 Attempting install via dnf..."
            $SUDO_CMD dnf install -y ncurses-compat-libs || true
        elif command -v pacman &> /dev/null; then
            echo "📦 Attempting install via pacman..."
            $SUDO_CMD pacman -S --noconfirm --needed ncurses5-compat-libs || true
        fi
    fi

    # 🔧 Fallback to ncurses6 -> ncurses5 symlink hack if package install failed or was unavailable
    if ! has_ncurses5 "$LOCAL_NCURSES_DIR"; then
        local NCURSES_LIB TINFO_LIB NCURSES_DIR TINFO_DIR
        NCURSES_LIB=$(find /usr/lib64 /lib64 /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu /usr/lib /lib -maxdepth 2 -name "libncurses.so.6*" -print -quit 2>/dev/null)
        TINFO_LIB=$(find /usr/lib64 /lib64 /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu /usr/lib /lib -maxdepth 2 -name "libtinfo.so.6*" -print -quit 2>/dev/null)

        if [ "$CAN_PRIV" == "true" ]; then
            echo "🔧 Package install unavailable or failed. Applying system ncurses6 symlink hack..."
            if [ -n "$NCURSES_LIB" ]; then
                NCURSES_DIR=$(dirname "$NCURSES_LIB")
                $SUDO_CMD ln -sf "$NCURSES_LIB" "$NCURSES_DIR/libncurses.so.5" || true
            fi
            if [ -n "$TINFO_LIB" ]; then
                TINFO_DIR=$(dirname "$TINFO_LIB")
                $SUDO_CMD ln -sf "$TINFO_LIB" "$TINFO_DIR/libtinfo.so.5" || true
            elif [ -n "$NCURSES_LIB" ]; then
                $SUDO_CMD ln -sf "$NCURSES_LIB" "$NCURSES_DIR/libtinfo.so.5" || true
            fi
            $SUDO_CMD ldconfig 2>/dev/null || $SUDO_CMD /sbin/ldconfig 2>/dev/null || true
        fi

        # User-space fallback when neither root nor sudo is available (or system symlink failed)
        if ! has_ncurses5 "$LOCAL_NCURSES_DIR"; then
            if [ -n "$NCURSES_LIB" ]; then
                echo "🔧 System symlink failed or no sudo; using user-space symlink in $LOCAL_NCURSES_DIR..."
                if mkdir -p "$LOCAL_NCURSES_DIR" 2>/dev/null \
                   && ln -sf "$NCURSES_LIB" "$LOCAL_NCURSES_DIR/libncurses.so.5" 2>/dev/null; then
                    if [ -n "$TINFO_LIB" ]; then
                        ln -sf "$TINFO_LIB" "$LOCAL_NCURSES_DIR/libtinfo.so.5" 2>/dev/null || true
                    else
                        ln -sf "$NCURSES_LIB" "$LOCAL_NCURSES_DIR/libtinfo.so.5" 2>/dev/null || true
                    fi
                else
                    echo "⚠️ Warning: Failed to create user-space ncurses5 symlink in $LOCAL_NCURSES_DIR."
                fi
            else
                echo "⚠️ Warning: Neither libncurses.so.5 nor libncurses.so.6 was found; host tools requiring ncurses5 may fail."
            fi
        fi
    fi

    if ! system_has_ncurses5 && [ -d "$LOCAL_NCURSES_DIR" ]; then
        export LD_LIBRARY_PATH="$LOCAL_NCURSES_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        echo "✅ Added $LOCAL_NCURSES_DIR to LD_LIBRARY_PATH"
    fi
}

compile_rom() {
    # 3. Environment Variables
    export TZ="Asia/Kolkata"

    # 📦 Install legacy Ncurses dependencies / apply compat symlinks (spes only)
    if [ "$DEVICE" == "spes" ]; then
        ensure_ncurses5
    fi

    # 4. Setup & Lunch
    set +eE   # 🛑 Turn OFF strict mode
    source <(curl -sf https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/rbe_env.sh) >/dev/null 2>&1
    source build/envsetup.sh
    if [ -n "$BUILD_TARGET" ]; then
        if [[ "$BUILD_TARGET" == *" "* ]]; then
            $BUILD_TARGET
        else
            lunch "$BUILD_TARGET"
        fi
        set -eE   # 🟢 Turn strict mode back ON for the actual compilation

        # Re-assert server hostname in case envsetup.sh or lunch overwrote it
        if [ "$SERVER_MODE" == "true" ]; then
            export BUILD_HOSTNAME="serverhive"
        fi

        # 5. Prep the output directory
        echo "Cleaning output directory..."
        m installclean
    else
        set -eE
        if [ "$SERVER_MODE" == "true" ]; then
            export BUILD_HOSTNAME="serverhive"
        fi
        echo "⏭️ Skipping lunch and installclean as requested (using full build command)..."
    fi

    # 6. Compilation with Logging
    echo "=========================================="
    echo "🔨 Starting compilation for $ROM_NAME..."
    if [ -n "$BUILD_TARGET" ]; then
        echo "🚀 Initiating Build for $BUILD_TARGET..."
    else
        echo "🚀 Initiating Build..."
    fi
    echo "=========================================="

    if [ -n "$BUILD_TG_MSG_ID" ]; then
        local INIT_COMP_MSG="🔨 <b>BUILDING ROM...</b>%0A%0A"
        INIT_COMP_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        INIT_COMP_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        INIT_COMP_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
        INIT_COMP_MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
        INIT_COMP_MSG+="• <b>Progress:</b> <code>[░░░░░░░░░░] 0%</code>%0A"
        INIT_COMP_MSG+="• <b>Elapsed:</b> 0m%0A"
        INIT_COMP_MSG+="• <b>Status:</b> Compiling...</blockquote>"
        edit_tg_msg "$BUILD_TG_MSG_ID" "$INIT_COMP_MSG"
    fi

    # Start live build progress monitor
    start_build_progress_monitor

    # Dynamically run whatever command the ROM needs
    rm -f "./out/siso_failed_commands.sh" "out/siso_failed_commands.sh" 2>/dev/null || true
    $BUILD_COMMAND

    # Stop live build progress monitor once compilation completes
    stop_build_progress_monitor

    # Calculate precise time taken
    END_TIME=$(date +%s)
    BUILD_MINUTES=$(((END_TIME - START_TIME) / 60))
    BUILD_HOURS=$((BUILD_MINUTES / 60))
    REMAINING_MINUTES=$((BUILD_MINUTES % 60))

    DISPLAY_TIME="${BUILD_MINUTES}m"
    if [ "$BUILD_HOURS" -gt 0 ]; then
        DISPLAY_TIME="${BUILD_HOURS}h ${REMAINING_MINUTES}m"
    fi

    if [ -n "$BUILD_TG_MSG_ID" ]; then
        local COMP_DONE_MSG="🔨 <b>BUILD COMPLETED</b>%0A%0A"
        COMP_DONE_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        COMP_DONE_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        COMP_DONE_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
        COMP_DONE_MSG+="• <b>Host:</b> ${BUILD_HOSTNAME}%0A"
        COMP_DONE_MSG+="• <b>Progress:</b> <code>[██████████] 100%</code>%0A"
        COMP_DONE_MSG+="• <b>Time:</b> ${DISPLAY_TIME}%0A"
        COMP_DONE_MSG+="• <b>Status:</b> Compilation finished successfully!</blockquote>"
        edit_tg_msg "$BUILD_TG_MSG_ID" "$COMP_DONE_MSG"
    fi

    echo "⏱️ Build finished in $DISPLAY_TIME."
}

locate_rom_zip() {
    TARGET_DIR="out/target/product/${DEVICE}"
    ROM_ZIP=$(ls -t ${TARGET_DIR}/*${DEVICE}*.zip 2>/dev/null | grep -viE '[-_]ota([-.]|$)|target_files' | head -n 1 || true)

    if [ -z "$ROM_ZIP" ] || [ ! -f "$ROM_ZIP" ]; then
        echo "❌ ROM zip not found in ${TARGET_DIR}."
        handle_error $LINENO
    fi

    # Compute checksums and size
    ROM_SIZE_HUMAN=$(du -h "$ROM_ZIP" 2>/dev/null | awk '{print $1}' || echo "Unknown")
    ROM_SHA256=$(sha256sum "$ROM_ZIP" 2>/dev/null | awk '{print $1}' || echo "Unknown")
    ROM_MD5=$(md5sum "$ROM_ZIP" 2>/dev/null | awk '{print $1}' || echo "Unknown")
}

process_artifacts() {
    # ==========================================
    # Post-Build Artifact Processing & Upload
    # ==========================================
    echo "=========================================="
    echo "☁️ Preparing files for Gofile upload..."
    echo "✅ Found ROM: $(basename "$ROM_ZIP")"

    ensure_jq
    if ! command -v jq &> /dev/null; then
        echo "❌ Failed to install 'jq' (no sudo/network)."
        handle_error $LINENO
    fi

    FILES_TO_UPLOAD=("$ROM_ZIP")

    # ==========================================
    # 📝 OTA JSON Metadata Generation / Handling
    # ==========================================
    echo "=========================================="
    echo "📝 Processing OTA JSON Metadata..."

    FILE_NAME=$(basename "$ROM_ZIP")
    REL_TAG=$(date +%y%m%d)

    # 🕒 Extract precise build datetime from ROM metadata
    EXTRACT_DIR=$(mktemp -d)
    unzip -p "$ROM_ZIP" META-INF/com/android/metadata > "$EXTRACT_DIR/metadata.txt" 2>/dev/null || true
    
    if grep -q "post-timestamp=" "$EXTRACT_DIR/metadata.txt" 2>/dev/null; then
        BUILD_DATETIME=$(grep "post-timestamp=" "$EXTRACT_DIR/metadata.txt" | cut -d= -f2 | tr -d '\r')
        echo "✅ Extracted precise build datetime from zip: $BUILD_DATETIME"
    else
        BUILD_DATETIME=$(date +%s)
        echo "⚠️ Warning: Could not extract precise datetime from zip, using current time: $BUILD_DATETIME"
    fi
    rm -rf "$EXTRACT_DIR"

    case $ROM_CHOICE in
        1)
            # 🟢 LineageOS Standard Structure (LineageOS 24.0 & LineageOS 20)
            echo "Generating standard ${DEVICE}.json for LineageOS..."
            FILE_SIZE=$(stat -c %s "$ROM_ZIP")
            FILE_HASH=$(sha256sum "$ROM_ZIP" | awk '{print $1}')
            GH_DOWNLOAD_URL="https://github.com/${GH_REPO}/releases/download/${REL_TAG}/${FILE_NAME}"
            JSON_FILE="${TARGET_DIR}/${DEVICE}.json"

            jq -n \
              --arg dt "$BUILD_DATETIME" \
              --arg fn "$FILE_NAME" \
              --arg id "$FILE_HASH" \
              --arg rt "UNOFFICIAL" \
              --arg sz "$FILE_SIZE" \
              --arg url "$GH_DOWNLOAD_URL" \
              --arg ver "$ROM_VERSION" \
              '[
                {
                  datetime: ($dt | tonumber),
                  type: $rt,
                  version: $ver,
                  files: [
                    {
                      filename: $fn,
                      sha256: $id,
                      size: ($sz | tonumber),
                      url: $url
                    }
                  ]
                }
              ]' > "$JSON_FILE"

            echo "✅ Created $JSON_FILE"
            FILES_TO_UPLOAD+=("$JSON_FILE")
            ;;

        2)
            # 🟢 LineageOS 22.2 Classic Response Structure
            echo "Generating classic response ${DEVICE}.json for LineageOS 22.2..."
            FILE_SIZE=$(stat -c %s "$ROM_ZIP")
            FILE_HASH=$(sha256sum "$ROM_ZIP" | awk '{print $1}')
            GH_DOWNLOAD_URL="https://github.com/${GH_REPO}/releases/download/${REL_TAG}/${FILE_NAME}"
            JSON_FILE="${TARGET_DIR}/${DEVICE}.json"

            jq -n \
              --arg dt "$BUILD_DATETIME" \
              --arg fn "$FILE_NAME" \
              --arg id "$FILE_HASH" \
              --arg rt "nightly" \
              --arg sz "$FILE_SIZE" \
              --arg url "$GH_DOWNLOAD_URL" \
              --arg ver "$ROM_VERSION" \
              '{
                response: [
                  {
                    datetime: ($dt | tonumber),
                    filename: $fn,
                    id: $id,
                    romtype: $rt,
                    size: ($sz | tonumber),
                    url: $url,
                    version: $ver
                  }
                ]
              }' > "$JSON_FILE"

            echo "✅ Created $JSON_FILE"
            FILES_TO_UPLOAD+=("$JSON_FILE")
            ;;

        3)
            # 🟡 Infinity-X Autogenerated Structure
            echo "Locating autogenerated JSON for Infinity-X..."
            # Infinity-X natively appends .json directly to the full zip filename (e.g., rom.zip.json)
            AUTO_JSON="${ROM_ZIP}.json"

            if [ -n "$AUTO_JSON" ] && [ -f "$AUTO_JSON" ]; then
                echo "✅ Found autogenerated JSON: $(basename "$AUTO_JSON")"
                FILES_TO_UPLOAD+=("$AUTO_JSON")
            else
                echo "⚠️ Warning: Expected Infinity-X JSON at $(basename "$AUTO_JSON") but it was not found."
            fi
            ;;

        4)
            # 🔵 YAAP Offset Payload Structure
            echo "Generating payload-nested ${DEVICE}.json for YAAP..."
            JSON_FILE="${TARGET_DIR}/${DEVICE}.json"

            python3 - <<EOF > "$JSON_FILE"
import zipfile, json

zip_path = "$ROM_ZIP"
filename = "$FILE_NAME"
datetime_val = int("$BUILD_DATETIME")

offset = 0
file_hash = ""
file_size = "0"
metadata_hash = ""
metadata_size = "0"

with zipfile.ZipFile(zip_path, 'r') as z:
    try:
        info = z.getinfo('payload.bin')
        offset = info.header_offset + 30 + len(info.filename) + len(info.extra)
    except KeyError:
        offset = 0

    try:
        with z.open('payload_properties.txt') as f:
            for line in f.read().decode('utf-8').splitlines():
                if '=' in line:
                    k, v = line.split('=', 1)
                    k = k.strip()
                    v = v.strip()
                    if k == 'FILE_HASH':
                        file_hash = v
                    elif k == 'FILE_SIZE':
                        file_size = v
                    elif k == 'METADATA_HASH':
                        metadata_hash = v
                    elif k == 'METADATA_SIZE':
                        metadata_size = v
    except KeyError:
        pass

data = {
    "response": [
        {
            "datetime": datetime_val,
            "filename": filename,
            "payload": [
                {
                    "offset": offset,
                    "FILE_HASH": file_hash,
                    "FILE_SIZE": file_size,
                    "METADATA_HASH": metadata_hash,
                    "METADATA_SIZE": metadata_size
                }
            ]
        }
    ]
}

print(json.dumps(data, indent=2))
EOF

            echo "✅ Created YAAP structure $(basename "$JSON_FILE")"
            FILES_TO_UPLOAD+=("$JSON_FILE")
            ;;

    esac

    # ==========================================
    # Append essential partition images
    # ==========================================
    for IMG in boot.img dtb.img dtbo.img vendor_boot.img; do
        if [ -f "${TARGET_DIR}/$IMG" ]; then
            FILES_TO_UPLOAD+=("${TARGET_DIR}/$IMG")
            echo "✅ Found Image: $IMG"
        else
            echo "⚠️ Warning: $IMG not found. Skipping."
        fi
    done

    # ==========================================
    # Generate Changelog from Gerrit & Custom Org
    # ==========================================
    if [[ "$ROM_NAME" == *"LineageOS"* ]] && { [ "$DEVICE" == "stone" ] || [ "$DEVICE" == "spes" ] || [ "$DEVICE" == "sweet" ]; }; then
        echo "=========================================="
        echo "📝 Generating Changelog..."
        local branch="$REPO_INIT_BRANCH"
        if [ -z "$branch" ]; then
            branch="lineage-24.0"
        fi

        echo "# LineageOS Changelog (${branch})" > source_changelog.txt
        echo "Generated on $(date)" >> source_changelog.txt
        echo "" >> source_changelog.txt

        local python_cmd="python3"
        if ! command -v python3 &>/dev/null && command -v python &>/dev/null; then
            python_cmd="python"
        fi

        $python_cmd - "$branch" "$ROM_NAME" <<'EOF' 2>/dev/null || true
import sys
import urllib.request
import json
import re

branch = sys.argv[1] if len(sys.argv) > 1 else "lineage-24.0"
rom_name = sys.argv[2] if len(sys.argv) > 2 else ""

headers = {
    "User-Agent": "Mozilla/5.0",
    "Accept": "application/vnd.github.v3+json"
}

all_projects = []

# Fetch custom commits from lineage-24-stone if LineageOS 24.0
if branch == "lineage-24.0" or rom_name == "LineageOS 24.0":
    org_name = "lineage-24-stone"
    target_user = "mayuresh2543"
    try:
        req = urllib.request.Request(f"https://api.github.com/orgs/{org_name}/repos?per_page=100", headers=headers)
        with urllib.request.urlopen(req, timeout=15) as resp:
            repos = json.loads(resp.read().decode("utf-8"))
    except Exception:
        repos = []

    for r in repos:
        repo_name = r.get("name")
        if not repo_name:
            continue
        commits_url = f"https://api.github.com/repos/{org_name}/{repo_name}/commits?per_page=100"
        try:
            req = urllib.request.Request(commits_url, headers=headers)
            with urllib.request.urlopen(req, timeout=15) as resp:
                commits = json.loads(resp.read().decode("utf-8"))
            
            repo_commits = []
            latest_ts = ""
            for c in commits:
                msg = c.get("commit", {}).get("message", "").splitlines()[0]
                if re.match(r"^Merge (branch|tag|remote-tracking branch|pull request)", msg, re.I):
                    continue
                
                committer_login = (c.get("committer") or {}).get("login", "").lower()
                committer_name = c.get("commit", {}).get("committer", {}).get("name", "").lower()
                author_login = (c.get("author") or {}).get("login", "").lower()
                author_name = c.get("commit", {}).get("author", {}).get("name", "").lower()
                
                if any(target_user in x for x in [committer_login, committer_name, author_login, author_name]):
                    date_raw = c.get("commit", {}).get("committer", {}).get("date") or c.get("commit", {}).get("author", {}).get("date") or ""
                    date_display = date_raw[:10] if date_raw else "Unknown"
                    if not latest_ts and date_raw:
                        latest_ts = date_raw
                    repo_commits.append(f"- [{date_display}] {msg}")
            
            if repo_commits:
                all_projects.append({
                    "name": f"{org_name}/{repo_name}",
                    "latest_ts": latest_ts or "0000",
                    "commits": repo_commits
                })
        except Exception:
            pass

# Fetch upstream commits from LineageOS Gerrit (up to 500 changes)
gerrit_url = f"https://review.lineageos.org/changes/?q=status:merged+branch:{branch}+-project:^.*_device_.*+-project:^.*mainline.*+(-project:^.*_kernel_.*+OR+project:^.*android_kernel_qcom_sm8350.*)+(-project:^.*android_hardware_.*+OR+project:^.*android_hardware_xiaomi.*)&n=500"

try:
    req = urllib.request.Request(gerrit_url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        content = resp.read().decode("utf-8")
        if content.startswith(")]}'"):
            content = content[4:].lstrip()
        gerrit_data = json.loads(content)
        
        by_project = {}
        for item in gerrit_data:
            proj = item.get("project", "Unknown")
            by_project.setdefault(proj, []).append(item)
            
        for proj, items in by_project.items():
            proj_commits = []
            latest_ts = ""
            for it in items:
                sub = it.get("subject", "")
                submitted = it.get("submitted") or it.get("updated") or ""
                date_display = submitted[:10] if submitted else "Unknown"
                if not latest_ts and submitted:
                    latest_ts = submitted
                proj_commits.append(f"- [{date_display}] {sub}")
            
            if proj_commits:
                all_projects.append({
                    "name": proj,
                    "latest_ts": latest_ts or "0000",
                    "commits": proj_commits
                })
except Exception:
    pass

# Sort all projects across all orgs by newest commit timestamp descending
all_projects.sort(key=lambda p: p["latest_ts"], reverse=True)

if all_projects:
    with open("source_changelog.txt", "a", encoding="utf-8") as out:
        for p in all_projects:
            out.write(f"### {p['name']}\n")
            for c in p["commits"]:
                out.write(f"{c}\n")
            out.write("\n")
EOF

        if [ -s source_changelog.txt ]; then
            echo "✅ Changelog saved to source_changelog.txt"
            FILES_TO_UPLOAD+=("source_changelog.txt")
        else
            echo "⚠️ Failed to generate changelog or empty."
        fi
    else
        echo "ℹ️ Skipping Changelog generation (Not LineageOS on stone/spes/sweet)"
    fi
}

upload_and_notify() {
    echo "------------------------------------------"
    SERVER=$(curl -s --connect-timeout 5 https://api.gofile.io/servers | jq -r '.data.servers[0].name' 2>/dev/null || true)
    USE_PIXELDRAIN=false
    PIXELDRAIN_API_KEY="89f5f646-bd8e-4210-826e-33f69930e0f7"

    if [ -z "$SERVER" ] || [ "$SERVER" == "null" ]; then
        echo "⚠️ Failed to fetch a Gofile server. API might be down. Falling back to Pixeldrain..."
        USE_PIXELDRAIN=true
    else
        echo "☁️ Uploading to Gofile Server: $SERVER"
    fi
    echo "------------------------------------------"

    MASTER_LINK=""
    GUEST_TOKEN=""
    FOLDER_ID=""
    UPLOADED_IDS=()

    if [ "$USE_PIXELDRAIN" == "true" ]; then
        FIRST_FILE="${FILES_TO_UPLOAD[0]}"
        FIRST_NAME=$(basename "$FIRST_FILE")
        UPLOAD_RES=$(upload_file_with_progress "$FIRST_FILE" "https://pixeldrain.com/api/file" "Pixeldrain" -u ":$PIXELDRAIN_API_KEY")
        SUCCESS=$(echo "$UPLOAD_RES" | jq -r '.success' 2>/dev/null || true)

        if [ "$SUCCESS" == "true" ]; then
            FILE_ID=$(echo "$UPLOAD_RES" | jq -r '.id' 2>/dev/null || true)
            UPLOADED_IDS+=("$FILE_ID")
            echo "✅ Uploaded $FILE_NAME! ID: $FILE_ID"
        else
            echo "❌ Failed to upload $FILE_NAME to Pixeldrain"
            echo "Response: $UPLOAD_RES"
            handle_error $LINENO
        fi

        if [ ${#FILES_TO_UPLOAD[@]} -gt 1 ]; then
            echo "⚡ Uploading remaining $((${#FILES_TO_UPLOAD[@]} - 1)) file(s) in parallel to Pixeldrain..."
            TMP_DIR=$(mktemp -d)

            UPLOAD_PIDS=()
            for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                (
                    FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                    RES=$(curl -s --retry 3 --connect-timeout 20 --max-time 1800 \
                        -u ":$PIXELDRAIN_API_KEY" \
                        -F "file=@${FILE_PATH}" \
                        "https://pixeldrain.com/api/file" || true)
                    echo "$RES" > "$TMP_DIR/res_$i.json"
                ) &
                UPLOAD_PIDS+=($!)
            done
            wait "${UPLOAD_PIDS[@]}"

            for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                FILE_NAME=$(basename "$FILE_PATH")
                RES=$(cat "$TMP_DIR/res_$i.json" 2>/dev/null || true)
                SUCCESS=$(echo "$RES" | jq -r '.success' 2>/dev/null || true)

                if [ "$SUCCESS" == "true" ]; then
                    FILE_ID=$(echo "$RES" | jq -r '.id' 2>/dev/null || true)
                    UPLOADED_IDS+=("$FILE_ID")
                    echo "✅ Uploaded $FILE_NAME! ID: $FILE_ID"
                else
                    echo "❌ Failed to upload $FILE_NAME to Pixeldrain"
                    echo "Response: $RES"
                    rm -rf "$TMP_DIR"
                    handle_error $LINENO
                fi
            done
            rm -rf "$TMP_DIR"
        fi

    else
        # Upload initial file to Gofile synchronously with progress to establish folder & token
        FIRST_FILE="${FILES_TO_UPLOAD[0]}"
        FIRST_NAME=$(basename "$FIRST_FILE")

        UPLOAD_RES=$(upload_file_with_progress "$FIRST_FILE" "https://${SERVER}.gofile.io/contents/uploadfile" "Gofile")
        STATUS=$(echo "$UPLOAD_RES" | jq -r '.status' 2>/dev/null || true)

        if [ "$STATUS" == "ok" ]; then
            echo "✅ Uploaded $FIRST_NAME!"
            MASTER_LINK=$(echo "$UPLOAD_RES" | jq -r '.data.downloadPage' 2>/dev/null || true)
            GUEST_TOKEN=$(echo "$UPLOAD_RES" | jq -r '.data.guestToken' 2>/dev/null || true)
            FOLDER_ID=$(echo "$UPLOAD_RES" | jq -r '.data.parentFolder' 2>/dev/null || true)
            echo "📁 Folder created! Grouping remaining files..."
        else
            echo "⚠️ Gofile upload failed for $FIRST_NAME. Switching to Pixeldrain fallback..."
            USE_PIXELDRAIN=true
        fi

        # Upload remaining files in parallel to Gofile
        if [ "$USE_PIXELDRAIN" == "false" ] && [ ${#FILES_TO_UPLOAD[@]} -gt 1 ]; then
            echo "⚡ Uploading remaining $((${#FILES_TO_UPLOAD[@]} - 1)) file(s) in parallel to Gofile..."
            TMP_DIR=$(mktemp -d)

            UPLOAD_PIDS=()
            for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                (
                    FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                    RES=$(curl -s --retry 3 --connect-timeout 20 --max-time 1800 \
                        -F "token=$GUEST_TOKEN" \
                        -F "folderId=$FOLDER_ID" \
                        -F "file=@${FILE_PATH}" \
                        "https://${SERVER}.gofile.io/contents/uploadfile" || true)
                    echo "$RES" > "$TMP_DIR/res_$i.json"
                ) &
                UPLOAD_PIDS+=($!)
            done
            wait "${UPLOAD_PIDS[@]}"

            for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                FILE_NAME=$(basename "$FILE_PATH")
                RES=$(cat "$TMP_DIR/res_$i.json" 2>/dev/null || true)
                STATUS=$(echo "$RES" | jq -r '.status' 2>/dev/null || true)

                if [ "$STATUS" == "ok" ]; then
                    echo "✅ Uploaded $FILE_NAME!"
                else
                    echo "⚠️ Gofile parallel upload failed for $FILE_NAME. Switching to Pixeldrain fallback..."
                    USE_PIXELDRAIN=true
                    break
                fi
            done
            rm -rf "$TMP_DIR"
        fi

        # If Gofile failed at any step, fallback to Pixeldrain upload
        if [ "$USE_PIXELDRAIN" == "true" ]; then
            echo "⚡ Re-uploading all ${#FILES_TO_UPLOAD[@]} file(s) to Pixeldrain..."
            UPLOADED_IDS=()

            FIRST_FILE="${FILES_TO_UPLOAD[0]}"
            FIRST_NAME=$(basename "$FIRST_FILE")
            UPLOAD_RES=$(upload_file_with_progress "$FIRST_FILE" "https://pixeldrain.com/api/file" "Pixeldrain" -u ":$PIXELDRAIN_API_KEY")
            SUCCESS=$(echo "$UPLOAD_RES" | jq -r '.success' 2>/dev/null || true)

            if [ "$SUCCESS" == "true" ]; then
                FILE_ID=$(echo "$UPLOAD_RES" | jq -r '.id' 2>/dev/null || true)
                UPLOADED_IDS+=("$FILE_ID")
                echo "✅ Uploaded $FILE_NAME! ID: $FILE_ID"
            else
                echo "❌ Failed to upload $FILE_NAME to Pixeldrain as well."
                echo "Response: $UPLOAD_RES"
                handle_error $LINENO
            fi

            if [ ${#FILES_TO_UPLOAD[@]} -gt 1 ]; then
                TMP_DIR=$(mktemp -d)

                UPLOAD_PIDS=()
                for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                    (
                        FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                        RES=$(curl -s --retry 3 --connect-timeout 20 --max-time 1800 \
                            -u ":$PIXELDRAIN_API_KEY" \
                            -F "file=@${FILE_PATH}" \
                            "https://pixeldrain.com/api/file" || true)
                        echo "$RES" > "$TMP_DIR/res_$i.json"
                    ) &
                    UPLOAD_PIDS+=($!)
                done
                wait "${UPLOAD_PIDS[@]}"

                for i in $(seq 1 $((${#FILES_TO_UPLOAD[@]} - 1))); do
                    FILE_PATH="${FILES_TO_UPLOAD[$i]}"
                    FILE_NAME=$(basename "$FILE_PATH")
                    RES=$(cat "$TMP_DIR/res_$i.json" 2>/dev/null || true)
                    SUCCESS=$(echo "$RES" | jq -r '.success' 2>/dev/null || true)

                    if [ "$SUCCESS" == "true" ]; then
                        FILE_ID=$(echo "$RES" | jq -r '.id' 2>/dev/null || true)
                        UPLOADED_IDS+=("$FILE_ID")
                        echo "✅ Uploaded $FILE_NAME! ID: $FILE_ID"
                    else
                        echo "❌ Failed to upload $FILE_NAME to Pixeldrain as well."
                        echo "Response: $RES"
                        rm -rf "$TMP_DIR"
                        handle_error $LINENO
                    fi
                done
                rm -rf "$TMP_DIR"
            fi
        fi
    fi

    if [ "$USE_PIXELDRAIN" == "true" ] && [ ${#UPLOADED_IDS[@]} -gt 0 ]; then
        echo "📁 Creating Pixeldrain List (Folder)..."
        
        FILES_JSON="["
        for i in "${!UPLOADED_IDS[@]}"; do
            FILES_JSON+="{\"id\":\"${UPLOADED_IDS[$i]}\", \"description\":\"\"}"
            if [ $i -lt $((${#UPLOADED_IDS[@]} - 1)) ]; then
                FILES_JSON+=","
            fi
        done
        FILES_JSON+="]"

        LIST_RES=$(curl -s -X POST -u ":$PIXELDRAIN_API_KEY" \
            -H "Content-Type: application/json" \
            -d "{\"title\": \"$ROM_NAME Update\", \"files\": $FILES_JSON}" \
            "https://pixeldrain.com/api/list" || true)

        LIST_SUCCESS=$(echo "$LIST_RES" | jq -r '.success' 2>/dev/null || true)
        
        if [ "$LIST_SUCCESS" == "true" ]; then
            LIST_ID=$(echo "$LIST_RES" | jq -r '.id' 2>/dev/null || true)
            MASTER_LINK="https://pixeldrain.com/l/$LIST_ID"
            echo "✅ Folder created successfully!"
        else
            echo "⚠️ Failed to create folder list. Fallback to single file link."
            MASTER_LINK="https://pixeldrain.com/u/${UPLOADED_IDS[0]}"
        fi
    fi

    echo "🎉 Main uploads complete for $ROM_NAME!"
    echo "🔗 Master Link: $MASTER_LINK"

    # ==========================================
    # 🚀 SEND SUCCESS NOTIFICATION
    # ==========================================
    if [ -n "$MASTER_LINK" ]; then
        echo "📱 Sending 'Build Success' notification..."

        SUCCESS_MSG="🚀 <b>BUILD SUCCESSFUL</b>%0A%0A"
        SUCCESS_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
        SUCCESS_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
        SUCCESS_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
        SUCCESS_MSG+="• <b>Time:</b> ${DISPLAY_TIME}%0A"
        if [ -n "$ROM_SIZE_HUMAN" ] && [ "$ROM_SIZE_HUMAN" != "Unknown" ]; then
            SUCCESS_MSG+="• <b>Size:</b> ${ROM_SIZE_HUMAN}%0A"
        fi
        if [ -n "$ROM_MD5" ] && [ "$ROM_MD5" != "Unknown" ]; then
            SUCCESS_MSG+="• <b>MD5:</b> <code>${ROM_MD5}</code>%0A"
        fi

        PROVIDER_NAME="Gofile"
        if [ "$USE_PIXELDRAIN" == "true" ] || [[ "$MASTER_LINK" == *"pixeldrain"* ]]; then
            PROVIDER_NAME="Pixeldrain"
        fi

        if [ -s source_changelog.txt ]; then
            CHANGELOG_URL=""
            
            # Upload changelog (Catbox -> paste.c-net.org -> Pixeldrain fallback)
            RES=$(curl -s --max-time 15 -F "reqtype=fileupload" -F "fileToUpload=@source_changelog.txt" https://catbox.moe/user/api.php | tr -d '\r\n' || true)
            if [[ "$RES" == http* ]]; then
                CHANGELOG_URL="$RES"
            else
                RES=$(curl -s --max-time 15 --data-binary @source_changelog.txt https://paste.c-net.org/ | tr -d '\r\n' || true)
                if [[ "$RES" == http* ]]; then
                    CHANGELOG_URL="$RES"
                else
                    PIXELDRAIN_API_KEY="89f5f646-bd8e-4210-826e-33f69930e0f7"
                    RES=$(curl -s --max-time 15 -u ":$PIXELDRAIN_API_KEY" -F "file=@source_changelog.txt" https://pixeldrain.com/api/file || true)
                    FILE_ID=$(echo "$RES" | jq -r '.id' 2>/dev/null || echo "$RES" | grep -o '"id":"[^"]*' | cut -d'"' -f4 || true)
                    if [ -n "$FILE_ID" ] && [ "$FILE_ID" != "null" ]; then
                        CHANGELOG_URL="https://pixeldrain.com/u/$FILE_ID"
                    fi
                fi
            fi

            if [ -n "$CHANGELOG_URL" ]; then
                SUCCESS_MSG+="• <b>Changelog:</b> <a href=\"${CHANGELOG_URL}\">View Latest Changes</a>%0A"
            fi
        fi

        SUCCESS_MSG+="• <b>Download:</b> <a href=\"${MASTER_LINK}\">Download on ${PROVIDER_NAME}</a></blockquote>"

        send_tg_msg "$SUCCESS_MSG"
        echo "✅ Notification sent!"
    fi
    echo "=========================================="
}

# ==========================================
# 🚀 MAIN EXECUTION PIPELINE
# ==========================================
send_start_notification
sync_repositories
compile_rom

# Locate the compiled ROM zip & checksums
locate_rom_zip

# Restore original stdout/stderr (gracefully terminates the background tee logger)
exec 1>&3 2>&4
sleep 1 # Flush buffers

# ==========================================
# ☁️ Post-Build Upload Confirmation
# ==========================================
DO_UPLOAD=true

if [ "$NO_UPLOAD_FLAG" == "true" ] || \
   [ "${AUTO_UPLOAD:-}" == "false" ] || [ "${AUTO_UPLOAD:-}" == "0" ] || [ "${AUTO_UPLOAD:-}" == "no" ]; then
    DO_UPLOAD=false
    echo ""
    echo "⏭️ Auto-upload disabled via argument/environment."
elif [ "$SERVER_MODE" == "true" ]; then
    echo ""
    echo "🤖 Server mode enabled: auto-uploading artifacts without confirmation."
elif [ -e /dev/tty ] || [ -t 0 ]; then
    echo ""
    echo "=========================================="
    echo "☁️ Artifact Upload Confirmation"
    echo "=========================================="
    echo "Target:  $ROM_NAME ($DEVICE_NAME)"
    echo "ROM Zip: $(basename "$ROM_ZIP") (${ROM_SIZE_HUMAN})"
    echo ""

    TTY_IN="/dev/tty"
    [ ! -e /dev/tty ] && TTY_IN="-"

    USER_CHOICE=""
    echo "Press Enter or 'y' to upload, or 'n' to keep files local only."
    read -r -t 60 -p "👉 Upload artifacts to cloud? [Y/n] (Auto-uploading in 60s): " USER_CHOICE < "$TTY_IN" || USER_CHOICE=""
    echo ""

    if [[ "$USER_CHOICE" =~ ^[Nn] ]]; then
        DO_UPLOAD=false
    fi
fi

if [ "$DO_UPLOAD" == "true" ]; then
    # Prepare OTA JSON metadata, partition images, and changelog for cloud upload
    process_artifacts

    if [ -f "$LOG_FILE" ] && command -v gzip &> /dev/null; then
        echo "=========================================="
        echo "🗜️ Compressing full execution log..."
        gzip -9 "$LOG_FILE"
        LOG_FILE="${LOG_FILE}.gz"
    fi

    # Append the compressed log file to the upload payload
    FILES_TO_UPLOAD+=("$LOG_FILE")

    upload_and_notify

    # Clean up log file to save space
    if [ -f "$LOG_FILE" ]; then
        echo "🧹 Deleting log file $LOG_FILE to save space..."
        rm -f "$LOG_FILE"
    fi
else
    echo "=========================================="
    echo "⏭️ Upload skipped."
    echo "📁 Build artifacts are stored locally in:"
    echo "   ${TARGET_DIR}"
    echo "   • ROM: $(basename "$ROM_ZIP") (${ROM_SIZE_HUMAN})"
    if [ -n "$ROM_MD5" ] && [ "$ROM_MD5" != "Unknown" ]; then
        echo "   • MD5: ${ROM_MD5}"
    fi
    if [ -f "$LOG_FILE" ]; then
        echo "   • Log: $LOG_FILE"
    fi
    echo ""
    echo "💡 To upload these artifacts later, run:"
    echo "   ./upload.sh ${DEVICE} ${ROM_CHOICE}"
    echo "=========================================="

    # Send local completion notification to Telegram
    LOCAL_FINISH_MSG="🏁 <b>BUILD FINISHED (LOCAL ONLY)</b>%0A%0A"
    LOCAL_FINISH_MSG+="<blockquote>• <b>Device:</b> ${DEVICE_NAME}%0A"
    LOCAL_FINISH_MSG+="• <b>ROM:</b> ${ROM_NAME}%0A"
    LOCAL_FINISH_MSG+="• <b>Android:</b> ${ANDROID_VERSION}%0A"
    LOCAL_FINISH_MSG+="• <b>Time:</b> ${DISPLAY_TIME}%0A"
    if [ -n "$ROM_SIZE_HUMAN" ] && [ "$ROM_SIZE_HUMAN" != "Unknown" ]; then
        LOCAL_FINISH_MSG+="• <b>Size:</b> ${ROM_SIZE_HUMAN}%0A"
    fi
    if [ -n "$ROM_MD5" ] && [ "$ROM_MD5" != "Unknown" ]; then
        LOCAL_FINISH_MSG+="• <b>MD5:</b> <code>${ROM_MD5}</code>%0A"
    fi
    LOCAL_FINISH_MSG+="• <b>Status:</b> Completed successfully (Upload skipped)</blockquote>"

    send_tg_msg "$LOCAL_FINISH_MSG"
fi
