#!/bin/sh
set -eu
helper_dir="$(cd "$(dirname "$0")/../Helpers" && pwd -P)"
export XDG_STATE_HOME="$HOME/Library/Application Support/AppReturn/Session"
printf '\nAppReturn · Вход в App Store через ipatool\nПосле входа вернитесь в AppReturn.\n\n'
exec "$helper_dir/ipatool" auth login
