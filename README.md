# Remote Encoder

Quick script to re-encode video files on a remote server with better hardware
Uses rsync for upload/download, and ffmpeg 


Upload (single-threaded) =(multithread)=> encode (global locked) -> download (concurrent)

# Usage

Usage: remote_encode.sh 

Is resumeable, from each stage (upload, encode, download)
If script fails, look through local & remote and delete partially encoded files (_tmp). 
Rsync files (.part) can be left alone

# Env

Dev environment (to be renamed test) prevents remote files from being deleted, so encoding
tests can be run
