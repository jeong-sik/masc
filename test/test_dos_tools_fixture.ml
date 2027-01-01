open Alcotest
open Masc

module Dos_tools = Dos_machine_tools.Make (struct
    include Machine_dos_host_events

    let parse_controller value =
      Validation.Id_shape.parse value |> Result.map (fun _ -> value)
  end)

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

let dispatch ~base_path ?(slot_cap = slot_cap) ?(agent = "dos-test") name assoc =
  match Machine_controller_contract.dos_tool_of_name name with
  | Some tool -> Dos_tools.dispatch ~base_path ~slot_cap ~agent ~tool ~arguments:(`Assoc assoc)
  | None -> fail (name ^ " is not a DOS tool")
;;

(* Ejects whatever machine is there, as whoever holds it: the machine is
   process-global and one test must not hand it to the next. *)
let eject_held () =
  let who =
    match Dos_lane.screen () with
    | Ok { Dos_lane.controller = Some holder; _ } -> holder
    | Ok _ | Error _ -> "test-cleanup"
  in
  ignore (Dos_lane.eject ~who ~announce:ignore () : (unit, Dos_lane.error) result)
;;

let with_workspace f =
  let base_path = Filename.temp_dir "masc-dos-tools-" "" in
  Fun.protect
    ~finally:(fun () ->
      Dos_lane.install_activity_observer None;
      (* The machine is process-global: a test that leaves one loaded would
         hand it to the next one. *)
      eject_held ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      f base_path)
;;

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let string_field name result =
  match member name (Tool_result.data result) with
  | Some (`String s) -> s
  | _ -> fail (Printf.sprintf "no %s in %s" name (Tool_result.message result))
;;

let int_field name result =
  match member name (Tool_result.data result) with
  | Some (`Int n) -> n
  | _ -> fail (Printf.sprintf "no %s in %s" name (Tool_result.message result))
;;

let bool_field name result =
  match member name (Tool_result.data result) with
  | Some (`Bool b) -> b
  | _ -> fail (Printf.sprintf "no %s in %s" name (Tool_result.message result))
;;

let is_completed result = Tool_result.failure_class result = None

let refused_before_any_effect name result =
  match result with
  | Tool_result.Failed
      { Tool_result.class_ = Tool_result.Workflow_rejection
      ; effect_disposition = Tool_result.Proven_pre_effect
      ; _
      } -> ()
  | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
    fail (name ^ " is not a refusal that declares no effect")
;;

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0
;;

(* A COM image that prints HI, then loops on the BIOS key read until one
   arrives, then terminates. The loop is the real idiom: a blocking read with
   an empty ring returns AX=0 here rather than blocking the whole process, and
   every DOS runtime spins on that. A program that fell straight through would
   exit before anyone could press anything.

   org 0x100: mov ah,9 / mov dx,msg / int 21h
              wait: mov ah,0 / int 16h / or ax,ax / jz wait
              int 20h / "HI$" *)
let hello_com =
  "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$"
;;

(* jmp $ -- a program that never asks the BIOS for a key, so a press runs its
   whole budget instead of settling on the first chunk. *)
let spinner_com = "\xeb\xfe"

(* Has its own INT 9 and shows every byte the keyboard sends, so its screen is
   the history of keys going down and up. In code page 437 the space bar is "9"
   going down and "╣" going up, x is "-" and "¡", and shift is "*" and "¬".

   org 0x100: mov ax,2509h / mov dx,handler / int 21h / self: jmp self
              handler: push ax / push es / push di / mov ax,0B800h / mov es,ax
              in al,60h / mov di,cs:[at] / cld / stosb / inc di / mov cs:[at],di
              mov al,20h / out 20h,al / pop di / pop es / pop ax / iret
              at: dw 0 *)
let key_watcher_com =
  "\xb8\x09\x25\xba\x0a\x01\xcd\x21\xeb\xfe\x50\x06\x57\xb8\x00\xb8\x8e\xc0\xe4\x60\x2e\x8b\x3e\x29\x01\xfc\xaa\x47\x2e\x89\x3e\x29\x01\xb0\x20\xe6\x20\x5f\x07\x58\xcf\x00\x00"
;;

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    Sys.mkdir dir 0o755
  end
;;

let programs_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos"
  |> fun d -> Filename.concat d "programs"
;;

let write_file path contents =
  Out_channel.with_open_bin path (fun oc -> output_string oc contents)
;;

let install_program ~base_path name contents =
  let dir = programs_dir ~base_path in
  mkdir_p dir;
  write_file (Filename.concat dir name) contents
;;

(* These two consent to discarding the previous autosave: most tests load more
   than once into one workspace and are about something other than the guard.
   The refusal is pinned by
   [test_a_load_that_would_discard_the_previous_autosave_is_refused] and
   test_dos_lane_autosave. *)
let load ~base_path name =
  dispatch ~base_path "masc_dos_load"
    [ ("program", `String name); ("discard_previous_autosave", `Bool true) ]

(* Setup for the tests that are about what happens after a load. The load's
   own result has its own test. *)
let boot ?(agent = "dos-test") ~base_path name =
  ignore
    (dispatch ~base_path ~agent "masc_dos_load"
       [ ("program", `String name); ("discard_previous_autosave", `Bool true) ]
      : Tool_result.result)

let saves_of ~base_path name =
  Filename.concat
    (Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos") "saves")
    name
;;

let install_game ~base_path name files =
  let dir = Filename.concat (programs_dir ~base_path) name in
  mkdir_p dir;
  List.iter (fun (f, contents) -> write_file (Filename.concat dir f) contents) files
;;

let unsaved result =
  match member "unsaved" (Tool_result.data result) with
  | Some (`List items) -> List.map (function `String u -> u | _ -> fail "unsaved item") items
  | _ -> fail (Printf.sprintf "no unsaved in %s" (Tool_result.message result))
;;

let controller result =
  match member "controller" (Tool_result.data result) with
  | Some (`String who) -> Some who
  | Some `Null | None -> None
  | Some _ -> fail "controller is neither a name nor null"
;;

let press_as ~base_path who key =
  dispatch ~base_path ~agent:who "masc_dos_press" [ ("keys", `List [ `String key ]) ]
;;

(* A hotseat game runs for hours, and the Keeper holding the controller can
   stop in that time. It will never pass, so a stopped holder is let go the
   next time a Keeper moves the machine. A finished stop removes the Keeper
   from the registry and keeps its meta, so that is the case pinned here. A
   Keeper that is running, or launching, keeps it, and so does a name that
   is not a Keeper. The check reads Keeper state, so it sits on the Keeper's
   own tool path, not the generic dispatch. *)
let keeper_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ ("name", `String name); ("activation_mode", `String "manual") ])
  with
  | Ok meta -> meta
  | Error error -> fail error
;;

type holder_state =
  | Stopped_and_gone
  | Running
  | Launching
  | Not_a_keeper

let with_holder ~base_path state name f =
  let config = Workspace.default_config base_path in
  let meta = keeper_meta name in
  let store_meta () =
    match Keeper_meta_store.replace_snapshot config meta with
    | Ok () -> ()
    | Error error -> fail error
  in
  (match state with
   | Stopped_and_gone -> store_meta ()
   | Running ->
     store_meta ();
     ignore (Keeper_registry.For_testing.register ~base_path name meta : Keeper_registry.registry_entry)
   | Launching ->
     store_meta ();
     ignore (Keeper_registry.register_offline ~base_path name meta : Keeper_registry.registry_entry)
   | Not_a_keeper -> ());
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path name)
    f
;;

(* Keeper calls below cross the real attached SDK worker. Direct handler
   helpers elsewhere in this file exercise the worker library itself. *)
let with_attached_workspace f =
  with_workspace (fun base_path ->
    Eio_main.run (fun env ->
      let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () ->
        Runtime_config_commit.For_testing.restore previous_runtime;
        Fs_compat.clear_fs ()) (fun () ->
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
          Eio.Switch.run (fun sw ->
            Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              let runtime_path = Filename.concat base_path "runtime.toml" in
              Out_channel.with_open_bin runtime_path (fun channel -> output_string channel {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
|});
              (match Runtime.init_default ~config_path:runtime_path with
               | Ok () -> () | Error detail -> fail detail);
              Lane_addon_runtime.For_testing.reset ();
              Machine_worker_fixture.with_dos ~clock:(Eio.Stdenv.clock env) ~sw ~base_path
                (fun ~invoke:_ ~detach -> let value = f base_path in detach (); value)))))))
;;

let keeper_call ~base_path who name arguments =
  let config = Workspace.default_config base_path in
  let exports = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:who).exports in
  let export = List.find (fun (export : Lane_addon_tool_export.t) -> export.tool.name=name) exports in
  Keeper_lane_addon_runtime.call ~config ~keeper_name:who ~export ~arguments
;;

(* LOADALL (0F 05) is an instruction the emulator does not implement: the core
   raises instead of misbehaving. When the core learns it, any other opcode it
   raises on takes its place. *)
let unimplemented = "\x0f\x05"

(* ---------- checkpoints ---------- *)

(* Echoes every key it is given and asks for the next one, forever: a program
   whose screen is the history of its input, so two runs that took the same
   keys from the same state show the same text.

   org 0x100: wait: mov ah,0 / int 16h / or ax,ax / jz wait
              mov dl,al / mov ah,2 / int 21h / jmp wait *)

let echo_com = "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\x88\xc2\xb4\x02\xcd\x21\xeb\xf0"

let save_as ?(agent = "dos-test") ~base_path slot =
  dispatch ~base_path ~agent "masc_dos_save" [ ("slot", `String slot) ]
;;

(* Consents to discarding the previous autosave: most tests restore after
   loading more than once and are about something other than the consent,
   which [test_restore_asks_before_discarding_the_previous_autosave] pins. *)
let restore_as ?(agent = "dos-test") ~base_path slot =
  dispatch ~base_path ~agent "masc_dos_restore"
    [ ("slot", `String slot); ("discard_previous_autosave", `Bool true) ]
;;

let mark () =
  match Dos_lane.current_publication () with
  | Dos_lane.Stable m | Dos_lane.Running m -> m
  | Dos_lane.No_screen -> fail "no machine is published"
;;

let checkpoints_dir ~base_path =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos") "checkpoints"
;;
