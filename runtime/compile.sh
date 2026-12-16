#!/bin/bash
set -e
cd "$(dirname "$0")"
cmake -S transcribe-cpp-sys-0.4.2 -B build -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_EXAMPLES=OFF -DTRANSCRIBE_METAL=OFF -DGGML_NATIVE=OFF
cmake --build build -j 5
