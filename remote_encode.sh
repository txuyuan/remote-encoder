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
readonly SSH_HOST="home-int" # script uses pre-configured ssh host to avoid storing keys
readonly LOG_FOLDER="/Users/txuyuan/Dev/mediaProjects/remote-encoder/logs"
readonly ENV_FILE="/Users/txuyuan/Dev/mediaProjects/remote-encoder/.env"
# assumes command won't be executed more than once per second
readonly FFMPEG_LOCK_FILE="/tmp/remote_encode_ffmpeg.lock" # only encode stage is thread-limited 
  
# environment
if ! [[ -e "${ENV_FILE}" ]]; then
  echo "[ERROR] Env file not found. PLS SET (default: prod)"
fi
source ${ENV_FILE}
echo "Environment: ${env}"

# logging
if [[ -d "${LOG_FOLDER}" ]]; then
  log_file="${LOG_FOLDER}/$(date +%Y-%m-%d_%H-%M-%S).log"
  touch "${log_file}"
  logging=1
  echo "Logging to ${log_file}"
else
  logging=0
  echo "[ERROR] Log folder not found: ${LOG_FOLDER}. Not logging."
fi

# encoder arg
FFMPEG_ENCODER=$1
shift
echo "Using ffmpeg encoder: ${FFMPEG_ENCODER}"
echo "Received $# files: $*"
if [[ -e "$FFMPEG_ENCODER" ]]; then
  echo "[ERROR] The set ffmpeg encoder is also the name of a file !! Confirm?"
fi

echo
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
    : #echo "[$(date +%H:%M:%S)] [${file}] Already downloaded. Skipping step"
  else
    echo "[$(date +%H:%M:%S)] [${file}] Downloading..."
    rsync -t --partial "${SSH_USER}@${SSH_HOST}:encode/enc_${file}" "enc_${file}.part"
    mv "enc_${file}.part" "enc_${file}"
    echo "[$(date +%H:%M:%S)] [${file}] Finished downloading!"
  fi
 
  # cleanup remote
  if [[ "${env}" == "dev" ]]; then
    echo "[dev] dry-deleting ${SSH_USER}@${SSH_HOST}://encode/${file} and encode/enc_${file}"
  else
    ssh ${SSH_USER}@${SSH_HOST} "rm -f encode/${file} encode/enc_${file}"
  fi

  echo "[$(date +%H:%M:%S)] [${file}] Completed remote encode of ${file}!"
}

encode(){
  local file=$1

  if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/enc_${file} ]"; then
    : #echo "[$(date +%H:%M:%S)] [${file}] Already encoded. Skipping step"
  else
    (
      echo "[$(date +%H:%M:%S)] [${file}] Queued for encoding-"
      flock -x 200 # claim ffmpeg encode lock

      echo "[$(date +%H:%M:%S)] [${file}] Encoding......"
      ssh ${SSH_USER}@${SSH_HOST} "ffmpeg -i encode/${file} -c:v ${FFMPEG_ENCODER} -loglevel error -hide_banner encode/enc_tmp_${file}" > /dev/null
      ssh ${SSH_USER}@${SSH_HOST} "mv encode/enc_tmp_${file} encode/enc_${file}" 
      echo "[$(date +%H:%M:%S)] [${file}] Finished encoding!"
      
    ) 200>${FFMPEG_LOCK_FILE} # auto-release lock^
  fi

  download_file "${file}"
}

main() {
  # init remote working directory if no exists
  echo "Initialising remote over ssh..."
  ssh ${SSH_USER}@${SSH_HOST} "mkdir -p encode" 
  # clear any partial encodes
  if ssh ${SSH_USER}@${SSH_HOST} "rm -v encode/enc_tmp_*"; then
    echo "Successfully cleared partially encoded files" 
  fi

  for file in "$@"; do
    echo "[$(date +%H:%M:%S)] [${file}] Starting processing"
    if [ -e enc_${file} ]; then
      echo "[$(date +%H:%M:%S)] [${file}] Full encode already completed. Skipping file"
    else
      # upload
      if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/${file} ]"; then
       : # echo "[$(date +%H:%M:%S)] [${file}] Already uploaded. Skipping step"
      else
        echo "[$(date +%H:%M:%S)] [${file}] Uploading..."
        rsync -t --partial --progress "${file}" "${SSH_USER}@${SSH_HOST}:encode/${file}.part"
        ssh ${SSH_USER}@${SSH_HOST} "mv encode/${file}.part encode/${file}" 
        echo "[$(date +%H:%M:%S)] [${file}] Finished uploading!"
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

if [ $logging -eq 1 ]; then
  main "$@" 2>&1 | tee -a "${log_file}"
else
  main "$@"
fi

