#!/usr/bin/bash

GAME_NAME="yuanshen"

exec "$(dirname -- "${BASH_SOURCE[0]}")/_Hyps" run "$GAME_NAME"
