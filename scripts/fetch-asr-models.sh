#!/usr/bin/env bash
# Fetch and unpack tinyasr models for bundling and for the offline unit tests.
#
# Usage: bash scripts/fetch-asr-models.sh [zh|en|vad|lid|all]...   (default: all)
#
#   zh   zh.tzf + VAD                (bundled by default)
#   en   en-es-it-pt.tzf + VAD       (bundled by default)
#   vad  silero_vad.onnx             (bundled by default)
#   lid  tinylid.bin                 (auto-detect only; downloaded on demand by the app)
#   all  zh + en + vad
#
# Env:
#   TINYASR_MODEL_DIR   directory with .gz files (skips the network when present)
#   ASR_MODEL_SOURCE    "github" (default) or "mirror"
set -euo pipefail

cd "$(dirname "$0")/.."

TINYASR_COMMIT="39021c5372df3d311c9968583c60331e03ab097b"
HF_REVISION="7a22af6ecb5b28aab96afb92be6b528b079a4d7d"

GH_RAW_BASE="https://raw.githubusercontent.com/dkaraush/tinyasr/${TINYASR_COMMIT}/models"
HF_MIRROR_BASE="https://hf-mirror.com/TelegramMessenger/TinyASR/resolve/${HF_REVISION}/models"

CACHE_DIR="tinyasr/model-cache"
OUT_DIR="${ASR_MODEL_OUT_DIR:-tinyasr/models-unpacked}"
mkdir -p "${CACHE_DIR}" "${OUT_DIR}"

RAW_SHA_ZH="77e634e6b16298862169df056b9f279dc9d4fd13f982eccc4f690c86a35e1bdd"
RAW_SHA_EN="93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3"
RAW_SHA_VAD="f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"
RAW_SHA_LID="fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"

ACTIVE_TMP=""
trap 'if [ -n "${ACTIVE_TMP}" ]; then rm -f "${ACTIVE_TMP}"; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

gunzip_matches_sha() {
    local gz="$1" expected="$2" actual
    actual="$(gzip -dc "${gz}" 2>/dev/null | shasum -a 256 | awk '{print $1}')" || return 1
    [ "${actual}" = "${expected}" ]
}

cache_gz_from_local() {
    local src="$1" dst="$2" tmp
    tmp="$(mktemp "${CACHE_DIR}/.copy.XXXXXX")" || return 1
    ACTIVE_TMP="${tmp}"
    if cp "${src}" "${tmp}"; then
        chmod 0644 "${tmp}" 2>/dev/null || true
        mv -f "${tmp}" "${dst}"
        ACTIVE_TMP=""
        return 0
    fi
    rm -f "${tmp}"
    ACTIVE_TMP=""
    return 1
}

unpack_verified_to_out() {
    local gz="$1" out_path="$2" raw_sha="$3" tmp_out
    tmp_out="$(mktemp "${OUT_DIR}/.unpack.XXXXXX")" || return 1
    ACTIVE_TMP="${tmp_out}"
    if gzip -dc "${gz}" > "${tmp_out}" 2>/dev/null \
        && [ "$(shasum -a 256 "${tmp_out}" | awk '{print $1}')" = "${raw_sha}" ]; then
        mv -f "${tmp_out}" "${out_path}"
        ACTIVE_TMP=""
        return 0
    fi
    rm -f "${tmp_out}"
    ACTIVE_TMP=""
    return 1
}

prepare_model() {
    local gz_name="$1" out_name="$2" raw_sha="$3"
    local cached_gz="${CACHE_DIR}/${gz_name}"
    local out_path="${OUT_DIR}/${out_name}"

    if [ -f "${out_path}" ]; then
        local out_sha
        out_sha="$(shasum -a 256 "${out_path}" | awk '{print $1}')"
        if [ "${out_sha}" = "${raw_sha}" ]; then
            echo "${out_name} already unpacked and verified"
            return 0
        fi
    fi

    local local_gz=""
    if [ -n "${TINYASR_MODEL_DIR:-}" ] && [ -f "${TINYASR_MODEL_DIR}/${gz_name}" ]; then
        local_gz="${TINYASR_MODEL_DIR}/${gz_name}"
    elif [ -f "../tinyasr/models/${gz_name}" ]; then
        local_gz="../tinyasr/models/${gz_name}"
    fi
    if [ -n "${local_gz}" ]; then
        if gunzip_matches_sha "${local_gz}" "${raw_sha}"; then
            if cache_gz_from_local "${local_gz}" "${cached_gz}" && unpack_verified_to_out "${cached_gz}" "${out_path}" "${raw_sha}"; then
                echo "Unpacked ${out_name} from local ${local_gz}"
                return 0
            fi
        else
            echo "WARNING: local ${local_gz} failed checksum; trying network" >&2
        fi
    fi

    if [ -f "${cached_gz}" ] && gunzip_matches_sha "${cached_gz}" "${raw_sha}"; then
        if unpack_verified_to_out "${cached_gz}" "${out_path}" "${raw_sha}"; then
            echo "Unpacked ${out_name} from cache"
            return 0
        fi
    fi

    local urls=("${GH_RAW_BASE}/${gz_name}" "${HF_MIRROR_BASE}/${gz_name}")
    if [ "${ASR_MODEL_SOURCE:-github}" = "mirror" ]; then
        urls=("${HF_MIRROR_BASE}/${gz_name}" "${GH_RAW_BASE}/${gz_name}")
    fi

    for url in "${urls[@]}"; do
        echo "Downloading ${url}"
        local part_gz
        part_gz="$(mktemp "${CACHE_DIR}/.${gz_name}.part.XXXXXX")" || continue
        ACTIVE_TMP="${part_gz}"
        if curl --fail --location --silent --show-error --retry 3 --retry-delay 2 \
            --connect-timeout 15 --speed-time 30 --speed-limit 10240 \
            -o "${part_gz}" "${url}"; then
            if mv -f "${part_gz}" "${cached_gz}"; then
                ACTIVE_TMP=""
                if gunzip_matches_sha "${cached_gz}" "${raw_sha}" \
                    && unpack_verified_to_out "${cached_gz}" "${out_path}" "${raw_sha}"; then
                    echo "Unpacked and verified ${out_name}"
                    return 0
                fi
            fi
            echo "Checksum mismatch after decompressing from ${url}" >&2
        fi
        rm -f "${part_gz}"
        ACTIVE_TMP=""
    done

    echo "ERROR: Failed to fetch verified ${gz_name}" >&2
    exit 1
}

run_one() {
    case "$1" in
        zh)
            prepare_model "zh.tzf.gz" "zh.tzf" "${RAW_SHA_ZH}"
            prepare_model "silero_vad.onnx.gz" "silero_vad.onnx" "${RAW_SHA_VAD}"
            ;;
        en)
            prepare_model "en-es-it-pt.tzf.gz" "en-es-it-pt.tzf" "${RAW_SHA_EN}"
            prepare_model "silero_vad.onnx.gz" "silero_vad.onnx" "${RAW_SHA_VAD}"
            ;;
        vad)
            prepare_model "silero_vad.onnx.gz" "silero_vad.onnx" "${RAW_SHA_VAD}"
            ;;
        lid)
            prepare_model "tinylid.bin.gz" "tinylid.bin" "${RAW_SHA_LID}"
            prepare_model "silero_vad.onnx.gz" "silero_vad.onnx" "${RAW_SHA_VAD}"
            ;;
        all)
            prepare_model "zh.tzf.gz" "zh.tzf" "${RAW_SHA_ZH}"
            prepare_model "en-es-it-pt.tzf.gz" "en-es-it-pt.tzf" "${RAW_SHA_EN}"
            prepare_model "silero_vad.onnx.gz" "silero_vad.onnx" "${RAW_SHA_VAD}"
            ;;
        *)
            echo "Usage: $0 [zh|en|vad|lid|all]..." >&2
            exit 2
            ;;
    esac
}

if [ "$#" -eq 0 ]; then
    run_one "all"
else
    for mode in "$@"; do
        run_one "${mode}"
    done
fi
