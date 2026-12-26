module Backend = Keeper_microvm_backend
open Keeper_sandbox_microvm_base

(* ── The work volume claims marker ────────────────────────────────────
   Volume names carry the keeper name but not its workspace, so two
   workspaces running same-named keepers share one work volume and neither
   can tell whether the other still wants it. A claim is the base path of a
   workspace whose keeper boots onto the volume, recorded in a marker file
   at the volume root. The marker sits above the keeper's jailed work root
   and is written by root helpers only, so the guest's user can neither
   create nor delete it. *)

let volume_claims_marker_name = ".masc-volume-claims.json"
let claims_guest_root = "/masc-claims"
let volume_claimant_env_var = "MASC_VOLUME_CLAIMANT"

(* ── Workspaces that left a volume ────────────────────────────────────
   One file per workspace beside the marker, named by the SHA-256 of its base
   path. The marker keeps its form, because an older version refuses one it
   does not know, and a script writes or removes one file without reading
   another workspace's. *)
let volume_left_dir_name = ".masc-volume-left"
let marker_tmp_suffix = ".tmp"

let claim_root_entries =
  [ volume_claims_marker_name; volume_claims_marker_name ^ marker_tmp_suffix; volume_left_dir_name ]
;;

let volume_left_name_env_var = "MASC_VOLUME_LEFT_NAME"
let volume_left_entry_env_var = "MASC_VOLUME_LEFT_ENTRY"

let volume_left_name ~claimant =
  Digestif.SHA256.(to_hex (digest_string claimant)) ^ ".json"
;;

let volume_claim_helper_name ~keeper_name =
  Keeper_sandbox_container_name.make
    (Keeper_sandbox_container_name.Micro_vm_volume_claim { keeper_name })
  |> Keeper_sandbox_container_name.to_string
;;

(* A claimant travels in one [--env] argument and is written inside JSON
   string quotes by the helper scripts, which do no escaping of their own:
   a base path carrying a quote, a backslash or a control character is
   refused here rather than silently mangled. Everything else a real base
   path contains -- spaces, unicode, '$', '%' -- travels as data. *)
let valid_volume_claimant claimant =
  claimant <> ""
  && String.for_all
       (function
         | '"' | '\\' | '\x7f' -> false
         | c -> c >= ' ')
       claimant
;;

(* The marker is one JSON array, one claimant per line, so the scripts can
   match a whole element by quoting it and never drop a claim they read.
   The [add] script only inserts: it re-emits every element it recognized
   and ours. The [release] script filters ours out and regenerates; when
   ours was the last claim the marker file is removed instead. Both refuse
   a marker outside the complete line-oriented array they know how to write,
   and both land the new file with one [mv], which is atomic on the same
   filesystem. Reading is [cat] alone, so the host's strict decoder parses
   that response. The byte comparison requires [cmp]; if the image lacks it,
   an existing marker is refused without modification. *)
let volume_claim_validate_script =
  {sh|validate_claim_line() {
  case "$1" in
    '"'*'"') value=${1#\"}; value=${value%\"} ;;
    *) return 1 ;;
  esac
  case "$value" in
    ''|*'"'*|*\\*|*[[:cntrl:]]*) return 1 ;;
  esac
  return 0
}
validate_marker() {
  state=open
  while :; do
    line=
    if IFS= read -r line; then newline=1
    elif [ -n "$line" ]; then newline=0
    else break; fi
    case "$state" in
      open)
        [ "$line" = '[' ] || return 1
        state=first ;;
      first)
        if [ "$line" = ']' ]; then state=closed
        else validate_claim_line "$line" || return 1; state=next; fi ;;
      next)
        if [ "$line" = ']' ]; then state=closed
        else
          case "$line" in
            ,*) validate_claim_line "${line#,}" || return 1 ;;
            *) return 1 ;;
          esac
        fi ;;
      closed) return 1 ;;
    esac
    if [ "$newline" -eq 1 ]; then printf '%s\n' "$line"
    else printf '%s' "$line"; fi
  done < "$marker"
  [ "$state" = closed ]
}|sh}
;;

(* The claim is written before the entry that says this workspace left goes. One
   that stops in between is still named on the volume, so what its record says is
   still looked at. *)
let volume_claim_add_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
LC_ALL=C
export LC_ALL
marker=%s
%s
tmp=$marker%s
if ! command -v cmp >/dev/null 2>&1; then
  printf 'claims marker byte comparison is unavailable\n' >&2
  exit 1
fi
if [ -f "$marker" ]; then
  if ! validate_marker > "$tmp" || ! cmp -s "$marker" "$tmp"; then
    rm -f "$tmp"
    printf 'claims marker is not a complete supported array\n' >&2
    exit 1
  fi
  rm -f "$tmp"
fi
forget_that_it_left() {
  if [ -n "${MASC_VOLUME_LEFT_NAME:-}" ]; then
    rm -f "$(dirname "$marker")/%s/$MASC_VOLUME_LEFT_NAME"
  fi
}
printf '[\n' > "$tmp"
first=1
present=0
if [ -f "$marker" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '['|']') ;;
      *)
        elem=${line#,}
        case "$elem" in
          '"'*'"')
            elem=${elem#\"}; elem=${elem%%\"}
            if [ "$elem" = "$MASC_VOLUME_CLAIMANT" ]; then present=1
            elif [ "$first" -eq 1 ]; then printf '"%%s"\n' "$elem" >> "$tmp"; first=0
            else printf ',"%%s"\n' "$elem" >> "$tmp"; fi ;;
          *) printf 'claims marker line is not a claimant\n' >&2; rm -f "$tmp"; exit 1 ;;
        esac ;;
    esac
  done < "$marker"
fi
if [ "$present" -eq 1 ]; then
  rm -f "$tmp"
  forget_that_it_left
  printf 'present\n'
  exit 0
fi
if [ "$first" -eq 1 ]; then printf '"%%s"\n' "$MASC_VOLUME_CLAIMANT" >> "$tmp"
else printf ',"%%s"\n' "$MASC_VOLUME_CLAIMANT" >> "$tmp"; fi
printf ']\n' >> "$tmp"
mv -f "$tmp" "$marker"
forget_that_it_left
printf 'added\n'|sh}
    (Filename.quote marker) volume_claim_validate_script marker_tmp_suffix volume_left_dir_name
;;

(* Reads [$marker]. *)
let write_left_entry_script =
  Printf.sprintf
    {sh|left=$(dirname "$marker")/%s
mkdir -p "$left"
printf '%%s\n' "$MASC_VOLUME_LEFT_ENTRY" > "$left/$MASC_VOLUME_LEFT_NAME.tmp"
mv -f "$left/$MASC_VOLUME_LEFT_NAME.tmp" "$left/$MASC_VOLUME_LEFT_NAME"|sh}
    volume_left_dir_name
;;

let volume_leave_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
marker=%s
%s
printf 'left\n'|sh}
    (Filename.quote marker) write_left_entry_script
;;

(* The workspace may have left for a different reason since the inventory read
   its entry. Only withdraw the exact missing-folder decision that was seen. *)
let volume_withdraw_gone_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
marker=%s
entry=$(dirname "$marker")/%s/$MASC_VOLUME_LEFT_NAME
if ! printf '%%s\n' "$MASC_VOLUME_GONE_ENTRY" | cmp -s - "$entry"; then
  printf 'changed\n'
  exit 0
fi
rm "$entry"
printf 'withdrawn\n'|sh}
    (Filename.quote marker) volume_left_dir_name
;;

(* One JSON object: the marker, or null when there is none, and what the
   workspaces that left wrote. The host decodes it whole. *)
let volume_workspaces_read_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
marker=%s
left=$(dirname "$marker")/%s
printf '{"claims":'
if [ -f "$marker" ]; then cat "$marker"; else printf 'null'; fi
printf ',"left":['
separator=
for entry in "$left"/*.json; do
  [ -f "$entry" ] || continue
  printf '%%s' "$separator"
  cat "$entry"
  separator=,
done
printf ']}\n'|sh}
    (Filename.quote marker) volume_left_dir_name
;;

(* That the workspace left is written before its claim goes: a helper that stops
   in between leaves both, and a claim beside such an entry holds nothing. A
   workspace that is not on the marker writes nothing, so that a volume nobody
   is known to use does not come to look like one that everybody left. When it
   left before, the answer is the one it got then. *)
let volume_claim_release_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
LC_ALL=C
export LC_ALL
marker=%s
%s
left_before() { [ -f "$(dirname "$marker")/%s/$MASC_VOLUME_LEFT_NAME" ]; }
if [ ! -f "$marker" ]; then
  if left_before; then printf 'released-last\n'; else printf 'absent\n'; fi
  exit 0
fi
tmp=$marker%s
if ! validate_marker > "$tmp" || ! cmp -s "$marker" "$tmp"; then
  rm -f "$tmp"
  printf 'claims marker is not a complete supported array\n' >&2
  exit 1
fi
rm -f "$tmp"
printf '[\n' > "$tmp"
first=1
found=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '['|']') ;;
    *)
      elem=${line#,}
      case "$elem" in
        '"'*'"')
          elem=${elem#\"}; elem=${elem%%\"}
          if [ "$elem" = "$MASC_VOLUME_CLAIMANT" ]; then found=1
          elif [ "$first" -eq 1 ]; then printf '"%%s"\n' "$elem" >> "$tmp"; first=0
          else printf ',"%%s"\n' "$elem" >> "$tmp"; fi ;;
        *) printf 'claims marker line is not a claimant\n' >&2; rm -f "$tmp"; exit 1 ;;
      esac ;;
  esac
done < "$marker"
if [ "$found" -eq 0 ]; then
  rm -f "$tmp"
  if left_before; then printf 'kept\n'; cat "$marker"; else printf 'not-claimed\n'; fi
  exit 0
fi
%s
if [ "$first" -eq 1 ]; then
  rm -f "$marker" "$tmp"
  printf 'released-last\n'
  exit 0
fi
printf ']\n' >> "$tmp"
mv -f "$tmp" "$marker"
printf 'kept\n'
cat "$marker"|sh}
    (Filename.quote marker) volume_claim_validate_script volume_left_dir_name
    marker_tmp_suffix write_left_entry_script
;;

let volume_claims_read_script_with ~marker =
  Printf.sprintf
    {sh|set -eu
marker=%s
if [ -f "$marker" ]; then cat "$marker"; fi|sh}
    (Filename.quote marker)
;;

let volume_claim_marker_guest_path =
  Filename.concat claims_guest_root volume_claims_marker_name
;;

let volume_claim_add_script = volume_claim_add_script_with ~marker:volume_claim_marker_guest_path
let volume_claim_release_script = volume_claim_release_script_with ~marker:volume_claim_marker_guest_path
let volume_claims_read_script = volume_claims_read_script_with ~marker:volume_claim_marker_guest_path
let volume_leave_script = volume_leave_script_with ~marker:volume_claim_marker_guest_path

let volume_workspaces_read_script =
  volume_workspaces_read_script_with ~marker:volume_claim_marker_guest_path
;;

(* The claims helper is one [container run --rm] of the keeper's own image:
   root, every capability dropped, no network, a read-only root. It needs no
   capability because it only reads and writes files on the mounted volume.
   The helper name is
   keeper-scoped and shared across workspaces, so two workspaces claiming
   at once collide on the name and the second run fails; that failure, and
   a name observed present before this one starts, both leave the marker
   untouched and are reported rather than retried. *)
let apple_volume_claim_run_argv ?(env = []) ~keeper_name ~volume_name ~image script =
  command_argv_for Backend.Apple_container
  @ [ "run"; "--rm"; "--name"; volume_claim_helper_name ~keeper_name
    ; "--user"; "0"; "--cap-drop"; "ALL"
    ; "--network"; "none"; "--read-only"
    ; "--entrypoint"; "/bin/sh"
    ; "--volume"; volume_name ^ ":" ^ claims_guest_root
    ]
  @ List.concat_map (fun (key, value) -> [ "--env"; key ^ "=" ^ value ]) env
  @ [ image; "-eu"; "-c"; script ]
;;

let apple_volume_claims_read_argv ~keeper_name ~volume_name ~image =
  apple_volume_claim_run_argv ~keeper_name ~volume_name ~image volume_claims_read_script
;;

(* A workspace that uses the volume again has not left it. *)
let apple_volume_claim_add_argv ~keeper_name ~volume_name ~image ~claimant =
  apple_volume_claim_run_argv
    ~env:
      [ volume_claimant_env_var, claimant
      ; volume_left_name_env_var, volume_left_name ~claimant
      ]
    ~keeper_name ~volume_name ~image volume_claim_add_script
;;

let left_entry ~claimant ~reason ~at =
  let entry =
    `Assoc [ "workspace", `String claimant; "reason", `String reason; "at", `String at ]
  in
  Yojson.Safe.to_string entry
;;

let left_entry_env ~claimant ~reason ~at =
  [ volume_left_name_env_var, volume_left_name ~claimant
  ; volume_left_entry_env_var, left_entry ~claimant ~reason ~at
  ]
;;

let apple_volume_withdraw_gone_argv ~keeper_name ~volume_name ~image ~claimant ~at =
  apple_volume_claim_run_argv
    ~env:
      [ volume_left_name_env_var, volume_left_name ~claimant
      ; "MASC_VOLUME_GONE_ENTRY", left_entry ~claimant ~reason:"workspace_gone" ~at
      ]
    ~keeper_name ~volume_name ~image
    (volume_withdraw_gone_script_with ~marker:volume_claim_marker_guest_path)
;;

let apple_volume_leave_argv ~keeper_name ~volume_name ~image ~claimant ~reason ~at =
  apple_volume_claim_run_argv
    ~env:(left_entry_env ~claimant ~reason ~at)
    ~keeper_name ~volume_name ~image volume_leave_script
;;

let apple_volume_workspaces_read_argv ~keeper_name ~volume_name ~image =
  apple_volume_claim_run_argv ~keeper_name ~volume_name ~image volume_workspaces_read_script
;;

let apple_volume_claim_release_argv ~keeper_name ~volume_name ~image ~claimant ~at =
  apple_volume_claim_run_argv
    ~env:
      ((volume_claimant_env_var, claimant)
       :: left_entry_env ~claimant ~reason:"keeper_removed" ~at)
    ~keeper_name ~volume_name ~image volume_claim_release_script
;;
