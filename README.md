# Remote Encoder

Quick script to re-encode video files on a remote server with better hardware

## Usage

Usage: remote_encode.sh <ffmpeg_encoder> [filenames]

Pls ensure the encoder (<ffmpeg_encoder>) is a valid encoder on the remote. 

**FILES**:
Pls set the logging folder & env file to the project folder

## Resumability

Stage 1: Upload (single-threaded)
Stage 2: Encode (single-threaded, but occurs concurrent with stage 1)
Stage 3: Download (concurrent in every way)

Script can be resumed from each stage. Partial encodes 
will be restarted, but partial file transfers can be resumed.

## Env
Dev environment: skips deleting remote files (so encoding tests can be run)

