#!/bin/sh
set -eu
export TAM_KNOWLEDGE_DIR="$(cd "$(dirname "$0")/.." && pwd)/knowledge"
reader=$1
"$reader" hi --pipe | grep -qi welcome
"$reader" show --pipe | grep -qi guide
"$reader" show first-steps --pipe | grep -qi 'first steps'
"$reader" search 'first steps' --pipe | grep -qi 'first steps'
