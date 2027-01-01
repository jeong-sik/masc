// The installer still starts a real process for each test program. Its
// response is tied to the child's PID, just as in the Swift entry point.
export const runtimeProgram = `[ "$#" -eq 1 ] && [ "$1" = "--runtime-info" ] || exit 1
printf '{"kind":"runtime-info","schemaVersion":1,"program":"%s","pid":%s}\\n' "\${0##*/}" "$$"`
