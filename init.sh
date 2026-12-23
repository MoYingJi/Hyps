#!/usr/bin/bash

# 兼容旧的初始化入口
exec "$(dirname -- "${BASH_SOURCE[0]}")/hyps" init "$@"
