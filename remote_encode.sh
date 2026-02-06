#!/bin/bash

# Uploads files to home server to encode
# Usage: remote_encode.sh <ffmpeg_encoder> [filenames]
# 
# This script is resumeable per stage (upload/encode/download). 
# If script fails, look through local & remote and delete partial files (_tmp/.part)
# Then re-run, and it will pickup at each stage

set -euo pipefail

readonly SSH_USER="txuyuan"
readonly SSH_HOST="home-ext"
readonly FFMPEG_LOCK_FILE="/tmp/remote_encode_ffmpeg.lock"

# ===== Initialise =====

FFMPEG_ENCODER=$1
echo "Using ${FFMPEG_ENCODER} as ffmpeg encoder"
shift
echo "Received files {$@}"
echo

read -p "Confirm [Y/n]: " confirm
if [[ "$confirm" != "" ]] && [[ "$confirm" != "y" ]]; then
  echo "Exiting"
  exit
fi
echo

# ===== Business Logic ======

download_file(){
  local file=$1

  if [ -f enc_${file} ]; then
    echo "==[${file}] Already downloaded. Skipping step"
  else
    echo "==[${file}] Downloading..."
    sftp ${SSH_USER}@${SSH_HOST}:<<<"get encode/enc_${file} enc_${file}.part"
    mv "enc_${file}.part" "enc_${file}"
    echo "==[${file}] Finished downloading!"
  fi
  
  echo "==[${file}] Completed remote encode of ${file}!"

  # Clear files, since already downloaded
  ssh ${SSH_USER}@${SSH_HOST} "rm -f encode/${file} encode/enc_${file}"
}

encode(){
  local file=$1

  if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/enc_${file} ]"; then
    echo "==[${file}] Already encoded. Skipping step"
  else
    (
      echo "==[${file}] Queued for encoding-"
      flock -x 200 # claim ffmpeg encode lock

      echo "==[${file}] Encoding......"
      ssh ${SSH_USER}@${SSH_HOST} "ffmpeg -i encode/${file} -c:v ${FFMPEG_ENCODER} -loglevel error -hide_banner encode/enc_${file}.part" > /dev/null
      ssh ${SSH_USER}@${SSH_HOST} "mv encode/enc_${file}.part encode/enc_${file}" 
      echo "==[${file}] Finished encoding!"
      
    ) 200>${FFMPEG_LOCK_FILE} # auto-release lock
  fi

  download_file "${file}"
}

main() {
  for file in "$@"; do
    if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/${file} ]"; then
      echo "==[${file}] Already uploaded. Skipping step"
    else
      echo "==[${file}] Uploading..."
      sftp ${SSH_USER}@${SSH_HOST}:<<<"put ${file} encode/${file}.part"
      ssh ${SSH_USER}@${SSH_HOST} "mv encode/_${file}.part encode/${file}" 
      echo "==[${file}] Finished uploading!"
    fi

    encode "${file}" &
  done

  wait
}

ssh ${SSH_USER}@${SSH_HOST} "mkdir -p encode" > /dev/null

cleanup() {
  (
    flock -n 200 || exit 0
    rm -f "${FFMPEG_LOCK_FILE}"
  ) 200>"${FFMPEG_LOCK_FILE}"
}
trap cleanup EXIT

main "$@"
echo "Finished. "
