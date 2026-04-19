

set -euo pipefail

readonly ENV_FILE="/Users/txuyuan/Dev/mediaProjects/remote-encoder/.env"
readonly FFMPEG_LOCK_FILE="/tmp/rmtenc_ffmpeg.lock" # encode stage is thread-limited 
readonly FFMPEG_ARGS="-preset slower -loglevel error -hide_banner"
  
# environment
if ! [[ -e "${ENV_FILE}" ]]; then
  echo "[ERROR] Env file not found. PLS SET (default: prod)"
fi
source ${ENV_FILE}
required_vars=("ENV" "SSH_USER" "SSH_HOST" "LOG_FOLDER")
for var in "${required_vars[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        log_error "Required environment variable not set: $var"
        exit 1
    fi
done
echo "Environment: ${ENV}"

# ==== threading starts here ====

child_subprocess() {
  output_filename="/tmp/rmtenc_$1.output"
  child "$@" > "$output_filename" 2>&1
}

child(){
  local target="$1"
  echo "[$(date +%H:%M:%S)] Starting processing"

  if [ -e enc_${target} ]; then
    echo "[$(date +%H:%M:%S)] File already completed. Skipping file"
    exit 0
  fi
  
  # upload
  if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/${target} ]"; then
    echo "[$(date +%H:%M:%S)] Already uploaded. Skipping step"
  else
    echo "[$(date +%H:%M:%S)] Uploading..."
    rsync -t --partial --progress "${target}" "${SSH_USER}@${SSH_HOST}:encode/${target}.part"
    ssh ${SSH_USER}@${SSH_HOST} "mv encode/${target}.part encode/${target}" 
    echo "[$(date +%H:%M:%S)] Finished uploading!"
  fi

  # encode
  if ssh ${SSH_USER}@${SSH_HOST} "[ -f encode/enc_${file} ]"; then
    echo "[$(date +%H:%M:%S)] Already encoded. Skipping step"
  else
    (
      echo "[$(date +%H:%M:%S)] Queued for encoding-"
      flock -x 200 # claim ffmpeg encode lock

      echo "[$(date +%H:%M:%S)] Encoding......"
      ssh ${SSH_USER}@${SSH_HOST} "ffmpeg ${FFMPEG_ARGS} -i encode/${file} -c:v ${FFMPEG_ENCODER} encode/enc_${file}.encpart" > /dev/null
      ssh ${SSH_USER}@${SSH_HOST} "mv encode/enc_${file}.encpart encode/enc_${file}" 
      echo "[$(date +%H:%M:%S)] Finished encoding!"
      
    ) 200>${FFMPEG_LOCK_FILE} # auto-release lock^
  fi

  # download
  echo "[$(date +%H:%M:%S)] Downloading..."
  rsync -t --partial "${SSH_USER}@${SSH_HOST}:encode/enc_${file}" "enc_${file}.part"
  mv "enc_${file}.part" "enc_${file}"
  echo "[$(date +%H:%M:%S)] Finished downloading!"
 
  echo "[$(date +%H:%M:%S)] Completed remote encode of ${file}!"
}

# for unexpected in-process shutdown
shutdown() {
  if ((${#pids[@]})); then
    kill "${pids[@]}" 2>/dev/null
  fi
  if [[ -n "$watcher_pid" ]]; then
    kill "$watcher_pid" 2>/dev/null
  fi
  wait "${pids[@]}" 2>/dev/null
  [[ -n "$watcher_pid" ]] && wait "$watcher_pid" 2>/dev/null
}

# args: filenames
output_watcher(){
  local targets=("$@") 
  local target_name_width=0 
  for f in "${targets[@]}"; do
    (( ${#f} > target_name_width )) && target_name_width=${#f}
  done

  for file in "${targets[@]}"; do 
    echo "starting $file"
  done
  local up clear
  up=$(tput cuu ${#targets[@]})
  clear=$(tput ed)

  while true; do 
    output=""
    for file in "${targets[@]}"; do 
      local path="/tmp/rmtenc_$file.output"
      if [[ -f "$path" ]]; then
        last_line=$(tail -n1 "$path")
      else
        last_line="[no file yet]"
      fi
  
      printf -v name "%-*s" "$target_name_width" "$file"
      output+="$name  : \t$last_line\n"
    done;
    printf "%b%b%b" "$up" "$clear" "$output"

    sleep 0.01 # clock interval
  done
}

initialise() {
  # init remote working directory if no exists
  echo "Initialising remote over ssh..."
  ssh ${SSH_USER}@${SSH_HOST} "mkdir -p encode" 
  # clear any partial encodes
  if ssh ${SSH_USER}@${SSH_HOST} "rm -v encode/enc_tmp_*"; then
    echo "Successfully cleared partially encoded files" 
  fi
}

main() {
  FFMPEG_ENCODER=$1 && shift
  echo "Using ffmpeg encoder: ${FFMPEG_ENCODER}"

  local targets=('$@')
  echo "Received ${#targets[@]} files: ${targets[@]}"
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
 
  initialise # do initial cleanup

  # setup traps for in-process shutdown
  trap 'shutdown; exit 130' SIGINT SIGTERM
  trap 'shutdown' EXIT

  # initiate chidren
  echo "initialising processes.."
  pids=()
  for i in "${targets[@]}"; do
    child_subprocess "$i" &
    pids+=("$!")
  done
  echo children: ${pids[@]}

  # initiate watcher
  output_watcher "${targets[@]}" &
  watcher_pid="$!"
  echo "watcher: $watcher_pid"

  # wait
  echo
  wait "${pids[@]}"
  sleep 0.1 # wait to show the last bit of output
  kill "$watcher_pid" 2>/dev/null
  wait "$watcher_pid" 2>/dev/null
  echo

  echo "finished all targets"
}

cleanup(){
  rm -f /tmp/rmtenc*.output
  rm -f $FFMPEG_LOCK_FILE
  (
    flock -n 200 || exit 0
    rm -f "${FFMPEG_LOCK_FILE}"
  ) 200>"${FFMPEG_LOCK_FILE}"
  
  # cleanup remote
  if [[ "${env}" == "dev" ]]; then
    echo "[dev] dry-deleting ${SSH_USER}@${SSH_HOST}://encode/${file} and encode/enc_${file}"
  else
    ssh ${SSH_USER}@${SSH_HOST} "rm -f encode/${file} encode/enc_${file}"
  fi
}
trap cleanup EXIT

main "$@"

