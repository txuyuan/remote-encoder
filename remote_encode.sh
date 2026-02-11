#!/bin/bash

# Uploads files to home server to encode
# Usage: remote_encode.sh <ffmpeg_encoder> [filenames]
# 
# This script is resumeable per stage (upload/encode/download). 
# If script fails, look through local & remote and delete partially encoded files (_tmp)
# Rsync is fully resumeable (.part)
# Then re-run, and it will pickup at each stage

set -euo pipefail

readonly SSH_USER="txuyuan"
readonly SSH_HOST="home-ext" # script assumes, for simplicity, pre-configured ssh host
readonly FFMPEG_LOCK_FILE="/tmp/remote_encode_ffmpeg.lock" # only encode stage is thread-limited 
  
# ===== Initialise =====
source /Users/txuyuan/Dev/mediaProjects/remote_encoder/.env # project permanent environment vars
echo "Environment: ${env}"

FFMPEG_ENCODER=$1
shift
echo "Using ffmpeg encoder: ${FFMPEG_ENCODER}"
echo "Received $# files: $*"
echo

if [[ -e "$FFMPEG_ENCODER" ]]; then
  echo "!! The set ffmpeg encoder is also the name of a file !! Confirm?"
  echo
fi

read -p "Confirm [Y/n]: " confirm
if [[ "$confirm" != "" ]] && [[ "$confirm" != "y" ]]; then
  echo "No. Exiting now"
  exit
fi
echo

# ===== Business Logic ======
# Stage 1: Upload (single-threaded)
# Stage 2: Encode (multithread, but limited at one thread)
# Stage 3: Download (concurrent)

download_file(){
  local file=$1

  if [ -f enc_${file} ]; then
    : #echo "[${file}] Already downloaded. Skipping step"
  else
    echo "[${file}] Downloading..."
    rsync -t --partial "${SSH_USER}@${SSH_HOST}:encode/enc_${file}" "enc_${file}.part"
    mv "enc_${file}.part" "enc_${file}"
    echo "[${file}] Finished downloading!"
  fi
 
  # cleanup remote
  if [[ "${env}" == "dev" ]]; then
    echo "[dev] dry-deleting ${SSH_USER}@${SSH_HOST}://encode/${file} and encode/enc_${file}"
  else
    ssh ${SSH_USER}@${SSH_HOST} "rm -f encode/${file} encode/enc_${file}"
  fi

  echo "[${file}] Completed remote encode of ${file}!"
}

encode(){
  local file=$1

  if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/enc_${file} ]"; then
    : #echo "[${file}] Already encoded. Skipping step"
  else
    (
      echo "[${file}] Queued for encoding-"
      flock -x 200 # claim ffmpeg encode lock

      echo "[${file}] Encoding......"
      ssh ${SSH_USER}@${SSH_HOST} "ffmpeg -i encode/${file} -c:v ${FFMPEG_ENCODER} -loglevel error -hide_banner encode/enc_tmp_${file}" > /dev/null
      ssh ${SSH_USER}@${SSH_HOST} "mv encode/enc_tmp_${file} encode/enc_${file}" 
      echo "[${file}] Finished encoding!"
      
    ) 200>${FFMPEG_LOCK_FILE} # auto-release lock^
  fi

  download_file "${file}"
}

main() {
  # init remote working directory if no exists
  ssh ${SSH_USER}@${SSH_HOST} "mkdir -p encode" > /dev/null
  # clear any partial encodes
  if ssh ${SSH_USER}@${SSH_HOST} "rm -v encode/enc_tmp_*"; then
    echo "Successfully cleared partially encoded files" 
  fi

  for file in "$@"; do
    if [ -e enc_${file} ]; then
      echo "[${file}] Full encode already completed. Skipping file"
    else
      # upload
      if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/${file} ]"; then
       : # echo "[${file}] Already uploaded. Skipping step"
      else
        echo "[${file}] Uploading..."
        rsync -t --partial --progress "${file}" "${SSH_USER}@${SSH_HOST}:encode/${file}.part"
        ssh ${SSH_USER}@${SSH_HOST} "mv encode/${file}.part encode/${file}" 
        echo "[${file}] Finished uploading!"
      fi

      # next stage
      encode "${file}" &
    fi
  done

  wait # block until all jobs finished
  echo "Finished. "
}

# sigint/sigkill trap
cleanup() {
  (
    flock -n 200 || exit 0
    rm -f "${FFMPEG_LOCK_FILE}"
  ) 200>"${FFMPEG_LOCK_FILE}"
}
trap cleanup EXIT

main "$@"

