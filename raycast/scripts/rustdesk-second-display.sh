#!/bin/sh
# @raycast.schemaVersion 1
# @raycast.title Toggle RustDesk Second Display
# @raycast.mode compact
# @raycast.packageName RustDesk
if [ ! -x "$HOME/.local/bin/rustdesk-displays" ]; then
    echo "Install the RustDesk display agent first."
    exit 1
fi
exec "$HOME/.local/bin/rustdesk-displays" toggle-secondary
