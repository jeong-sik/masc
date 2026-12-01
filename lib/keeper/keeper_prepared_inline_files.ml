module FS = Keeper_tool_filesystem_runtime

type operation = Read of FS.prepared_read | Edit of FS.prepared_edit | Write of FS.prepared_write
