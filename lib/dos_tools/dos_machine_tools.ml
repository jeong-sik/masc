(** Machine operations and ordered event buffering. The embedding process
    supplies publication and controller-identity validation. *)
module type HOST = sig
  val relay : author:string -> string -> unit
  val parse_controller : string -> (string, string) result
end

(* The last screen encoded. [Dos_lane] hands out one string of pixels until the
   machine moves, so an input's answer and the observation that follows it ask
   for the same PNG. *)
let last_png : (string * string) option Atomic.t = Atomic.make None

let png_of ({ width; height; rgb; watches_keys = _ } : Dos_lane.frame) =
  match Atomic.get last_png with
  | Some (pixels, png) when pixels == rgb -> Ok png
  | Some _ | None ->
    let encoded = Rgb_png.encode ~width ~height ~rgb in
    Result.iter (fun png -> Atomic.set last_png (Some (rgb, png))) encoded;
    encoded
;;

module Make (Host : HOST) = struct
(** DOS lane tools — the workspace DOS machine, reachable from a keeper.

    Like the MSX machine, this second machine lives in the server.
    [masc_dos_load] boots a program, [masc_dos_screen] reads it,
    [masc_dos_press] and [masc_dos_step] move its time, [masc_dos_eject] ends
    it. The machine is {!Dos_lane}'s: one per workspace, in this process,
    shared by every caller.

    The observation is text: a DOS text page is characters, and this lane
    hands them over as UTF-8 with code page 437 kept, so a keeper with no
    vision runtime reads the game directly. [settled] samples empty keyboard polls and unchanged screen memory;
    it does not establish a final prompt. Machine-step budget consumption,
    actual guest instructions, and emulated clocks are reported separately. *)

open Tool_args

open Result.Syntax

(* A refusal happens before the machine is touched: a malformed argument, a
   machine someone else holds, a slot that does not exist. Left undeclared, a
   failure reads as effect-outcome-unknown, and a Keeper turn that called this
   tool ends over a slot name with a dot in it instead of reading the refusal
   and trying again. The MSX tools declare the same (msx_machine_tools.ml,
   [refuse]). *)
let reject ?(data = `Null) ~tool_name ~start_time message =
  Tool_result.make_err ~tool_name ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect ~start_time ~data message
;;

(* A read that failed. It is the server's failure and not the caller's, and it
   changed nothing. *)
let read_failed ?(data = `Null) ~tool_name ~start_time message =
  Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure
    ~effect_disposition:
      (Lane_addon_tool_result.effect_told (Machine_pad_laws.ending_of Reads_only Broke_off))
    ~start_time ~data message
;;

(* The machine pads its text page to a full grid, 80x25 or 40x25 by video
   mode, all U+0020 where nothing was written. A graphics mode leaves the
   text page as it was, which for a game that never wrote text is a blank
   grid, and that grid of spaces (about 2 KB at 80x25) went out with every
   observation. Dropping the spaces after a row's last glyph and the empty
   rows after the last glyph moves no glyph: each keeps its column and its
   row, and empty rows in the middle stay. Only U+0020 counts as padding. The
   page is UTF-8 and no multibyte sequence contains the byte 0x20, so a cut
   never lands inside a code point. *)
let trim_text_page page =
  let rec padding_start row i =
    if i > 0 && row.[i - 1] = ' ' then padding_start row (i - 1) else i
  in
  let trim_row row = String.sub row 0 (padding_start row (String.length row)) in
  let rec drop_empty_head = function
    | "" :: rest -> drop_empty_head rest
    | rows -> rows
  in
  String.split_on_char '\n' page
  |> List.map trim_row
  |> List.rev
  |> drop_empty_head
  |> List.rev
  |> String.concat "\n"
;;

let frame_ascii_key = "frame_ascii"

(* What every answer about the machine says. The mounted files are not here:
   they change when a machine is installed, so the load and the restore that
   install one say them ([files_field]), and a screen read says them when asked
   ([asked_files]). Each key press repeated them before. *)
let observation_fields (o : Dos_lane.observation) =
  [ ("steps", `Int o.steps)
  ; ("video_mode", `String (Printf.sprintf "%02xh" o.video_mode))
  ; ("frame", `String (Printf.sprintf "%dx%d" o.width o.height))
  ; ("cs_ip", `String (Printf.sprintf "%04x:%04x" o.cs o.ip))
  ; ("psp", `String (Printf.sprintf "%04x" o.psp))
  ; ("exited", `Bool o.exited)
  ; ("exit_code", `Int o.exit_code)
  ; ("halted", `Bool o.halted)
  ; ("waiting_for_key", `Bool o.waiting_for_key)
  ; ("watches_keys", `Bool o.watches_keys)
  ; ("ticks", `Int o.ticks)
  ; ("screen_text", `String (trim_text_page o.screen_text))
  ; ("frame_nonblack", `Int o.frame_nonblack)
  ; (frame_ascii_key, `String o.frame_ascii)
  ; ("program", match o.program with Some p -> `String p | None -> `Null)
  ; ("controller", match o.controller with Some c -> `String c | None -> `Null)
  ; ("saves_name", match o.saves_name with Some name -> `String name | None -> `Null)
  ]
;;

let files_field (o : Dos_lane.observation) =
  ("files", `List (List.map (fun f -> `String f) o.files))
;;

(* [frame_ascii] shows where something is drawn. The frame as a picture shows
   that and what it says, so an answer that carries the picture leaves the grid
   out: 2.4 KB of each answer on 2026-12-30, twice over in a kept result. *)
let without_frame_ascii fields = List.remove_assoc frame_ascii_key fields

(* The answer of an input call whose frame was captured after it ran. *)
let beside_picture (result : Tool_result.result) : Tool_result.result =
  match result with
  | Tool_result.Completed ({ Tool_result.data = `Assoc fields; _ } as payload) ->
    Tool_result.Completed
      { payload with Tool_result.data = `Assoc (without_frame_ascii fields) }
  | Tool_result.Completed _ | Tool_result.Deferred _ | Tool_result.Failed _ -> result
;;

(* What the autosave at the end of a call did. A program that has exited
   wrote none, and the field says nothing rather than "false": the call did
   not fail to save, there was nothing to save. "saved": true means the
   rename reached the OS, not that it is durable: a crash before the
   directory entry lands can still resurrect the previous checkpoint. *)
let autosave_fields = function
  | Dos_lane.Not_attempted -> []
  | Dos_lane.Autosaved -> [ ("autosave", `Assoc [ ("saved", `Bool true) ]) ]
  | Dos_lane.Autosave_failed reason ->
    [ ("autosave", `Assoc [ ("saved", `Bool false); ("reason", `String reason) ]) ]
;;

let ran_fields (r : Dos_lane.ran) =
  [ ("steps_run", `Int r.Dos_lane.steps_run)
  ; ("instructions_run", `Int r.Dos_lane.instructions_run)
  ; ("elapsed_cycles", `Int r.Dos_lane.elapsed_cycles)
  ; ("settled", `Bool r.Dos_lane.settled)
  ; ("input_requests", `Int r.Dos_lane.input_requests)
  ; ("keys_pressed", `Int r.Dos_lane.keys_pressed)
  ; ("unsaved", `List (List.map (fun u -> `String u) r.Dos_lane.unsaved))
  ]
  @ autosave_fields r.Dos_lane.autosave
;;

(* A call runs up to [Dos_lane.max_steps_per_call] machine steps under the
   lane's stdlib lock, a noticeable fraction of a second. On a system thread
   the server's other fibers keep running meanwhile; a fiber that reaches
   the lock waits on its own thread too, since every lane call goes through
   here. Only the lane call moves: the announcements it queues are posted
   afterwards, on the fiber, because posting takes an Eio lock. *)
let off_domain f = Eio_guard.run_in_systhread ~label:"dos-lane" f

(* Which DOS core this server was built with, on the two answers a caller
   reads first: the load and the screen. A black screen from a core that
   lacks a fix looks the same as a game bug until this says the core differs
   from the CI pin. *)
let core_field = ("core", Dos_lane.core_to_yojson Dos_lane.core)

(* The lane's files live under <.masc>/dos: the ledger, and programs/ — the
   inventory an operator fills by hand. A DOS game is rarely one file, so a
   name in programs/ may be a directory: its executable boots and everything
   beside it is mounted where the guest opens files. A keeper never needs a
   host path. *)
let dos_dir ~base_path = Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.dos_dirname
let programs_dir ~base_path = Filename.concat (dos_dir ~base_path) "programs"

(* Named whole-machine checkpoints. Beside saves/, not inside it: saves/
   holds one directory per inventory name, and a program may be called
   anything. *)
let checkpoints_dir ~base_path = Filename.concat (dos_dir ~base_path) "checkpoints"

(* What the autosave slot holds, as the fields a caller reading a No_machine
   refusal or the program-less inventory needs to decide whether to resume:
   what it is, when, by whom, and the one line that does it. A file that is
   there but does not read is said so, not left out. *)
(* What a checkpoint is, whichever slot holds it. *)
let checkpoint_status_fields (s : Dos_lane.autosave_status) =
  [ ("program", `String s.Dos_lane.program)
  ; ("steps", `Int s.Dos_lane.steps)
  ; ("saved_by", `String s.Dos_lane.saved_by)
  ; ("mtime", `String (Time_codec.rfc3339_of_unix s.Dos_lane.mtime))
  ]
;;

(* A checkpoint in one of the two slots a restart leaves behind, with the
   command that brings it back. *)
let slot_status_fields ~slot (s : Dos_lane.autosave_status) =
  checkpoint_status_fields s
  @ [ ( "resume"
      , `String (Printf.sprintf "masc_machine_restore machine=dos slot=%s" (Machine_checkpoint.slot_to_string slot)) )
    ]
;;

let slot_status_json ~slot s = `Assoc (slot_status_fields ~slot s)

let held_fields ~slot = function
  | Dos_lane.Held s -> slot_status_fields ~slot s
  | Dos_lane.Held_unreadable reason -> [ ("unreadable", `String reason) ]
;;

(* What the two autosave slots hold. After a restart this is all that is left of
   a campaign: the autosave is the last state, and the previous autosave can be
   the only copy of the one before it. *)
type autosave_slots =
  { current : Dos_lane.autosave_lookup
  ; previous : Dos_lane.autosave_lookup
  }

(* An unreadable slot is static: without this gate every No_machine refusal
   and every program-less load would warn again for the same file. Warn once
   per base path, slot and reason; a changed file warns again. The set only
   holds slot keys, so it stays tiny. *)
let unreadable_warned : (string * string * string, unit) Hashtbl.t = Hashtbl.create 8
let unreadable_warned_lock = Mutex.create ()

(* Reads both slots on a system thread: each read decompresses and checksums a
   whole machine body, work that does not belong on the event loop. *)
let lookup_autosave_slots ~base_path =
  let dir = checkpoints_dir ~base_path in
  let found =
    off_domain (fun () ->
      { current = Dos_lane.lookup_autosave ~dir
      ; previous = Dos_lane.lookup_previous_autosave ~dir
      })
  in
  let warn which = function
    | Dos_lane.Autosave_unreadable reason ->
      let key = (base_path, which, reason) in
      let fresh =
        Mutex.protect unreadable_warned_lock (fun () ->
          if Hashtbl.mem unreadable_warned key then false
          else (Hashtbl.add unreadable_warned key (); true))
      in
      if fresh then Log.DosLog.warn "masc_dos %s: %s" which reason
    | Dos_lane.No_autosave | Dos_lane.Autosave _ -> ()
  in
  warn "autosave" found.current;
  warn "previous autosave" found.previous;
  found
;;

let lookup_fields ~key ~slot = function
  | Dos_lane.No_autosave -> []
  | Dos_lane.Autosave s -> [ (key, slot_status_json ~slot s) ]
  | Dos_lane.Autosave_unreadable reason -> [ (key, `Assoc [ ("unreadable", `String reason) ]) ]
;;

(* [start_failure] is why this worker's start could not restore the autosave,
   given only while the autosave is still the file it tried. Then the autosave
   is named with that reason and without the command that resumes it: the
   command is what just failed. *)
let autosave_slots_fields ~start_failure { current; previous } =
  (match start_failure, current with
   | Some reason, Dos_lane.Autosave s ->
     [ ( "autosave"
       , `Assoc (checkpoint_status_fields s @ [ ("restore_failed_at_start", `String reason) ]) )
     ]
   | None, (Dos_lane.Autosave _ | Dos_lane.No_autosave | Dos_lane.Autosave_unreadable _)
   | Some _, (Dos_lane.No_autosave | Dos_lane.Autosave_unreadable _) ->
     lookup_fields ~key:"autosave" ~slot:Dos_lane.autosave_slot current)
  @ lookup_fields ~key:"previous_autosave" ~slot:Dos_lane.autosave_prev_slot previous
;;

(* [reject]'s [~data] defaults to [`Null], and Tool_bridge (tool_bridge.ml)
   only drops a [`Null] one from the model-facing message; a [`Null] and an
   [`Assoc []] are not the same to it. A lookup with nothing in either slot must
   reach [reject] as the same [`Null] a plain refusal always carried, not as an
   empty object that turns every ordinary No_machine refusal into a JSON
   envelope. *)
let reject_data_of_fields = function
  | [] -> `Null
  | fields -> `Assoc fields
;;

let describe_held = function
  | Dos_lane.Held s ->
    Printf.sprintf "%s, %d steps, saved by %s, file mtime %s" s.Dos_lane.program s.Dos_lane.steps
      s.Dos_lane.saved_by (Time_codec.rfc3339_of_unix s.Dos_lane.mtime)
  | Dos_lane.Held_unreadable reason -> Printf.sprintf "a file this server cannot read (%s)" reason
;;

let held_of_lookup = function
  | Dos_lane.No_autosave -> None
  | Dos_lane.Autosave s -> Some (Dos_lane.Held s)
  | Dos_lane.Autosave_unreadable reason -> Some (Dos_lane.Held_unreadable reason)
;;

(* What a caller needs next when it asks for a machine and none is loaded. The
   lane cannot say: with no machine it holds no checkpoint directory, so the
   slots are looked up here, where [base_path] is known. Restoring is the first
   answer whenever something is saved, because [masc_dos_restore] works with no
   machine loaded, and a restore of either autosave slot discards nothing. A
   load replaces the previous autosave with its first save, so [discards] says
   what a load would discard: [None] when the previous slot is empty, and then
   no consent is needed. *)
type no_machine_guidance =
  | Restore_autosave of
      { autosave : Dos_lane.autosave_status
      ; discards : Dos_lane.held_autosave option
      }
  | Unreadable_autosave of
      { reason : string
      ; discards : Dos_lane.held_autosave option
      }
  | Restore_failed_at_start of
      { reason : string
      ; discards : Dos_lane.held_autosave option
      }
      (* the autosave reads, but it is the file this worker could not
         restore when it started: restoring it again would fail again *)
  | Restore_previous_autosave of Dos_lane.autosave_status
  | Unreadable_previous_autosave of string
  | Load_a_program

(* [start_failure] is why this worker's start did not restore the autosave,
   given only while the autosave is still the file it tried. [discards] is what
   a load would be refused for ([Dos_save_laws.would_lose]). *)
let no_machine_guidance ~start_failure { current; previous } =
  let discards =
    Dos_save_laws.would_lose Dos_lane.Keep_previous_autosave
      (fun () -> held_of_lookup previous)
      (fun () -> held_of_lookup current)
    |> Option.map (fun (discard : _ Dos_save_laws.discard) -> discard.previous)
  in
  match current, previous, start_failure with
  | Dos_lane.Autosave _, _, Some reason -> Restore_failed_at_start { reason; discards }
  | Dos_lane.Autosave autosave, _, None -> Restore_autosave { autosave; discards }
  | Dos_lane.Autosave_unreadable reason, _, (Some _ | None) ->
    Unreadable_autosave { reason; discards }
  | Dos_lane.No_autosave, Dos_lane.Autosave status, (Some _ | None) ->
    Restore_previous_autosave status
  | Dos_lane.No_autosave, Dos_lane.Autosave_unreadable reason, (Some _ | None) ->
    Unreadable_previous_autosave reason
  | Dos_lane.No_autosave, Dos_lane.No_autosave, (Some _ | None) -> Load_a_program
;;

let no_machine_message guidance =
  let slot = Machine_checkpoint.slot_to_string in
  let current = slot Dos_lane.autosave_slot and previous = slot Dos_lane.autosave_prev_slot in
  let refusal = Dos_lane.error_to_string Dos_lane.No_machine in
  let consent =
    "discard_previous_autosave=true"
  in
  match guidance with
  | Load_a_program -> refusal ^ ": call masc_machine_load first"
  | Restore_previous_autosave s ->
    Printf.sprintf
      "%s. There is no autosave, but %s holds %s. Resume it with masc_machine_restore machine=dos slot=%s."
      refusal previous (describe_held (Dos_lane.Held s)) previous
  | Unreadable_previous_autosave reason ->
    Printf.sprintf "%s. There is no autosave, and %s is a file this server cannot read (%s)."
      refusal previous reason
  | Restore_autosave { autosave; discards = None } ->
    Printf.sprintf
      "%s. An autosave is waiting: %s. Resume it with masc_machine_restore machine=dos slot=%s. \
       masc_machine_load starts a different program instead; the autosave then moves to %s \
       and stays there."
      refusal (describe_held (Dos_lane.Held autosave)) current previous
  | Restore_autosave { autosave; discards = Some held } ->
    Printf.sprintf
      "%s. An autosave is waiting: %s. Resume it with masc_machine_restore machine=dos slot=%s, which \
       leaves %s as it is. masc_machine_load starts a different program instead; its first \
       save would replace what %s holds (%s), so it needs %s."
      refusal (describe_held (Dos_lane.Held autosave)) current previous previous
      (describe_held held) consent
  | Restore_failed_at_start { reason; discards = None } ->
    Printf.sprintf
      "%s. An autosave is there, but this worker could not restore it when it started: %s. \
       masc_machine_load starts a program instead; the autosave then moves to %s and stays \
       there."
      refusal reason previous
  | Restore_failed_at_start { reason; discards = Some held } ->
    Printf.sprintf
      "%s. An autosave is there, but this worker could not restore it when it started: %s. \
       masc_machine_load starts a program instead; its first save would replace what %s holds \
       (%s), so it needs %s."
      refusal reason previous (describe_held held) consent
  | Unreadable_autosave { reason; discards = None } ->
    Printf.sprintf
      "%s. An autosave file is there but this server cannot read it: %s. masc_machine_load \
       moves it to %s and starts the program."
      refusal reason previous
  | Unreadable_autosave { reason; discards = Some held } ->
    Printf.sprintf
      "%s. An autosave file is there but this server cannot read it: %s. %s holds %s, which \
       masc_machine_load would replace, so it needs %s."
      refusal reason previous (describe_held held) consent
;;

(* Which file is at the autosave slot. A write replaces the slot atomically
   with a new file, so another device, inode, size or time is another
   autosave. *)
type file_identity =
  { device : int
  ; inode : int
  ; size : int
  ; modified : float
  }

let autosave_identity ~base_path =
  match Unix.stat (Machine_checkpoint.path ~dir:(checkpoints_dir ~base_path) Dos_lane.autosave_slot) with
  | st ->
    Some
      { device = st.Unix.st_dev
      ; inode = st.Unix.st_ino
      ; size = st.Unix.st_size
      ; modified = st.Unix.st_mtime
      }
  | exception Unix.Unix_error _ -> None
;;

(* Why this worker's start did not restore the autosave, with the file it
   tried, kept for the worker's lifetime. The worker's container keeps no
   log, so a caller finds the reason in the no-machine answer. *)
type start_failure =
  { reason : string
  ; tried : file_identity option
  }

let start_failure : start_failure option Atomic.t = Atomic.make None

(* The start's reason, while the autosave is still the file it tried. *)
let start_failure_on_current_autosave ~base_path =
  match Atomic.get start_failure with
  | None -> None
  | Some { reason; tried = Some tried } when Some tried = autosave_identity ~base_path ->
    Some reason
  | Some { reason = _; tried = (Some _ | None) } -> None
;;

(* The start's reason once the autosave is another file: kept for the
   worker's lifetime. While it is the same file, the autosave's own fields
   carry it ([autosave_slots_fields]). *)
let earlier_start_failure_fields ~on_current_autosave =
  match on_current_autosave, Atomic.get start_failure with
  | Some _, (Some _ | None) | None, None -> []
  | None, Some { reason; tried = _ } -> [ ("restore_failed_at_start", `String reason) ]
;;

(* The answer to a call that needs a machine when none is loaded: after an
   eject, or after a worker start that had nothing to resume or could not
   restore it. It says what the two autosave slots hold, how to resume, and
   why the start did not, when it tried. Every other refusal is unaffected. *)
let no_machine ~extra ~base_path ~tool_name ~start_time =
  let found = lookup_autosave_slots ~base_path in
  let start_failure = start_failure_on_current_autosave ~base_path in
  let message = no_machine_message (no_machine_guidance ~start_failure found) in
  Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~data:
      (reject_data_of_fields
         (autosave_slots_fields ~start_failure found
          @ earlier_start_failure_fields ~on_current_autosave:start_failure
          @ extra))
    message
;;

(* [masc_dos_load], or [masc_dos_restore] of a named slot, would start a machine
   whose first save replaces the previous autosave, and the call did not
   consent. A refusal
   before anything changed: it names what would be lost, what survives, and
   both ways forward. *)
let would_discard_previous ~tool_name ~start_time
    (discard : Dos_lane.held_autosave Dos_save_laws.discard) =
  let slot = Machine_checkpoint.slot_to_string in
  let current = slot Dos_lane.autosave_slot and previous = slot Dos_lane.autosave_prev_slot in
  let message =
    Printf.sprintf
      "nothing was done: %s holds %s, and the first save of the new machine would replace \
       it. The current autosave (%s) would move to %s and survive there. To keep what %s \
       holds, restore it first with masc_machine_restore machine=dos slot=%s (that asks for \
       nothing) and save it under a name. To go on and discard it, make the same call again \
       with discard_previous_autosave=true."
      previous (describe_held discard.previous) (describe_held discard.current)
      previous previous previous
  in
  let data =
    [ ( "would_discard"
      , `Assoc
          (("slot", `String previous)
           :: held_fields ~slot:Dos_lane.autosave_prev_slot discard.previous) )
    ; ( "moves_to_previous"
      , `Assoc
          (("slot", `String current)
           :: held_fields ~slot:Dos_lane.autosave_slot discard.current) )
    ]
  in
  reject ~tool_name ~start_time ~data:(`Assoc data) message
;;

(* Whether the caller can ask in another way, or the machine or a file failed
   under a call that was right. *)
let class_of : Dos_lane.error -> Tool_result.tool_failure_class = function
  | Dos_lane.Activity_disabled | Dos_lane.Activity_unobserved | Dos_lane.No_machine
  | Dos_lane.Invalid_request _ | Dos_lane.Held_by _ | Dos_lane.Other_program _
  | Dos_lane.Would_discard_previous_autosave _
  | Dos_lane.No_room (Machine_checkpoint.Full _)
  | Dos_lane.Checkpoint_refused
      ( Machine_checkpoint.No_slot _ | Machine_checkpoint.Other_machine _
      | Machine_checkpoint.Other_format _ ) ->
    Tool_result.Workflow_rejection
  | Dos_lane.Unreadable _ | Dos_lane.Guest_fault _ | Dos_lane.Mark_gone _
  | Dos_lane.Unsaveable _
  | Dos_lane.No_room (Machine_checkpoint.Uncounted _)
  | Dos_lane.Checkpoint_refused
      (Machine_checkpoint.Corrupt _ | Machine_checkpoint.Unreadable _) ->
    Tool_result.Runtime_failure
;;

(* The lane says how far the call got, and what its caller is told of the
   effect follows from that alone. *)
let of_lane_error ~tool_name ~start_time error =
  let ending = Machine_pad_laws.ending_of Changes_state (Dos_lane.reach error) in
  Tool_result.make_err ~tool_name ~class_:(class_of error)
    ~effect_disposition:(Lane_addon_tool_result.effect_told ending) ~start_time
    (Dos_lane.error_to_string error)
;;

(* [png] adds the frame for a model that reads images: the observation's text,
   then the PNG. [with_picture] says the answer carries the frame, here or as
   content its caller adds, and leaves [frame_ascii] out. *)
let of_lane ?(extra = []) ?png ?(with_picture = Option.is_some png) ~base_path ~tool_name
    ~start_time
    (result : (Dos_lane.observation, Dos_lane.error) result) =
  match result with
  | Ok o ->
    let fields = observation_fields o in
    let data = `Assoc ((if with_picture then without_frame_ascii fields else fields) @ extra) in
    let content_blocks =
      Option.map
        (fun png ->
          [ Llm_provider.Types.Text (Yojson.Safe.to_string data)
          ; Llm_provider.Types.image_block ~media_type:"image/png"
              ~source:(Llm_provider.Types.Base64 (Base64.encode_exn png))
          ])
        png
    in
    Tool_result.make_ok ~tool_name ~start_time ~data ?content_blocks ()
  | Error Dos_lane.No_machine -> no_machine ~extra ~base_path ~tool_name ~start_time
  | Error (Dos_lane.Would_discard_previous_autosave discard) ->
    would_discard_previous ~tool_name ~start_time discard
  | Error
      (( Dos_lane.Activity_disabled | Dos_lane.Activity_unobserved | Dos_lane.Invalid_request _
       | Dos_lane.Unreadable _ | Dos_lane.Held_by _ | Dos_lane.Guest_fault _
       | Dos_lane.Mark_gone _ | Dos_lane.Unsaveable _ | Dos_lane.Checkpoint_refused _
       | Dos_lane.Other_program _ | Dos_lane.No_room _ ) as error) ->
    of_lane_error ~tool_name ~start_time error
;;

let of_lane_run ?(extra = []) ~base_path ~tool_name ~start_time
    (result : (Dos_lane.observation * Dos_lane.ran, Dos_lane.error) result) =
  match result with
  | Ok (o, r) ->
    (match r.Dos_lane.autosave with
     | Dos_lane.Autosave_failed reason -> Log.DosLog.warn "masc_dos autosave: %s" reason
     | Dos_lane.Not_attempted | Dos_lane.Autosaved -> ());
    of_lane ~base_path ~tool_name ~start_time ~extra:(ran_fields r @ extra) (Ok o)
  | Error e -> of_lane ~base_path ~tool_name ~start_time (Error e)
;;

(* A load answers with the machine it installed. A guest fault during boot is
   still a load: the machine exists and the caller holds the controller, so
   [boot] says how far it got instead of an error that reads as "nothing was
   loaded". *)
let boot_fields = function
  | Dos_lane.Booted _ -> [ ("boot", `Assoc [ ("status", `String "booted") ]) ]
  | Dos_lane.Boot_faulted fault ->
    let kind, message =
      match fault with
      | Dos_lane.Unimplemented_instruction message -> ("unimplemented_instruction", message)
      | Dos_lane.Core_exception message -> ("core_exception", message)
    in
    [ ( "boot"
      , `Assoc
          [ ("status", `String "faulted"); ("kind", `String kind); ("fault", `String message) ] )
    ]
;;

let of_lane_load ?(extra = []) ~base_path ~tool_name ~start_time
    (result : (Dos_lane.observation * Dos_lane.boot, Dos_lane.error) result) =
  match result with
  | Ok (o, (Dos_lane.Booted ran as boot)) ->
    of_lane_run ~base_path ~tool_name ~start_time
      ~extra:(files_field o :: boot_fields boot @ extra) (Ok (o, ran))
  | Ok (o, (Dos_lane.Boot_faulted _ as boot)) ->
    of_lane ~base_path ~tool_name ~start_time
      ~extra:(files_field o :: boot_fields boot @ extra) (Ok o)
  | Error e -> of_lane ~base_path ~tool_name ~start_time (Error e)
;;

(* What a program wrote on earlier machines, one directory per inventory
   name. Keyed by the inventory name, not the executable: two games may both
   boot a MAIN.EXE. *)
let saves_dir ~base_path name = Filename.concat (Filename.concat (dos_dir ~base_path) "saves") name

(* The names in [dir], or [Error] when the directory is there and will not
   read (permissions, a vanished mount). The message carries the host path and
   stays here: the caller says only that the inventory is unavailable. *)
let entries_of dir =
  match
    if Fs_compat.is_directory dir then
      Sys.readdir dir
      |> Array.to_list
      |> List.filter (fun f -> not (String.starts_with ~prefix:"." f))
      |> List.sort String.compare
    else []
  with
  | names -> Ok names
  | exception Sys_error message -> Error message
;;

let programs_available ~base_path = entries_of (programs_dir ~base_path)

let canonical_root path =
  match Unix.realpath path with
  | real -> real
  | exception Unix.Unix_error _ -> path
;;

(* Names come from the opened owned directory, so a temporary pathname swap
   cannot leak another directory's entries even when it is restored before
   the final validation. *)
let entries_of_stable ?inventory_root ?(before_read = fun _ -> ()) ?(after_read = fun _ -> ()) ~ownership_root dir =
  let ownership_root = match inventory_root with
    | None -> canonical_root ownership_root
    | Some root -> Fs_compat.owned_inventory_root_path root in
  match Fs_compat.read_owned_directory ?inventory_root ~before_read ~after_read ~ownership_root dir with
  | Error _ -> Error ()
  | Ok names ->
    Ok (List.filter (fun name -> not (String.starts_with ~prefix:"." name)) names)
;;

(* A bad inventory entry must become a bounded result rather than a blocking
   open (a FIFO with no writer) or an exception containing the host path.
   Fs_compat binds containment and identity to the descriptor it reads: the
   earlier realpath is only a name check, while lstat/open/fstat and the
   parent-chain revalidation are the actual read boundary. *)
let read_regular_file ~ownership_root path =
  let ownership_root = canonical_root ownership_root in
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Ok (Some contents) -> Ok contents
  | Ok None | Error _ -> Error "entry is unavailable"
;;

(* Spelling the name safely is not the whole boundary. Sys.file_exists and
   open both follow symbolic links, so an entry linked at a file outside
   programs/ would be read into guest memory and handed back out 256 bytes at
   a time by masc_dos_peek. The check is therefore on the resolved path, not
   on the spelling: everything this lane opens has to really live under
   programs/. A link inside the inventory still works; one that leaves it is
   refused. *)
let within ~root path =
  match (Unix.realpath root, Unix.realpath path) with
  | exception Unix.Unix_error _ -> None
  | root_real, real ->
    if String.equal real root_real
       || String.starts_with ~prefix:(root_real ^ Filename.dir_sep) real
    then Some real
    else None
;;

type entry_kind = Directory | Regular | Other | Unavailable

let entry_kind path =
  try
    match (Unix.stat path).Unix.st_kind with
    | Unix.S_DIR -> Directory
    | Unix.S_REG -> Regular
    | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> Other
  with
  | Unix.Unix_error _ | Sys_error _ -> Unavailable
;;

let owned_entry_kind ~ownership_root path =
  match within ~root:ownership_root path with
  | Some real -> entry_kind real
  | None -> Unavailable
;;

let is_program_name name =
  let lower = String.lowercase_ascii name in
  Filename.check_suffix lower ".exe" || Filename.check_suffix lower ".com"
;;

(* Inside a directory the executable is the one the caller named with
   [boot], else the one named after the inventory entry, else the only
   .exe/.com there. The same selector feeds inventory and load so a caller
   sees the file that the loader will actually run. *)
let select_executable ?boot ~identity_name ~dir_name files =
  let beside one = List.filter (fun f -> not (String.equal f one)) files in
  let folded = String.lowercase_ascii in
  match boot with
  | Some wanted ->
    (match List.filter (fun f -> String.equal (folded f) (folded wanted)) files with
     | one :: _ when is_program_name one -> Ok (one, beside one)
     | one :: _ ->
       Error (Printf.sprintf "%s is not a .exe or .com: boot names the program to run" one)
     | [] -> Error (Printf.sprintf "%s holds no file named %s" dir_name wanted))
  | None ->
    let programs = List.filter is_program_name files in
    let stem = folded (Filename.basename identity_name) in
    let named =
      List.filter (fun f -> String.equal (folded (Filename.remove_extension f)) stem) programs
    in
    (match (named, programs) with
     | [ one ], _ | [], [ one ] -> Ok (one, beside one)
     | [], [] -> Error (Printf.sprintf "%s holds no .exe or .com" dir_name)
     | _, many ->
       Error
         (Printf.sprintf "%s holds several programs (%s); name the one to boot with boot"
            dir_name (String.concat ", " many)))
;;

(* Returns the executable and the rest of the directory beside it, so its
   caller reads each file exactly once. *)
let executable_in ?boot ~identity_name ~ownership_root dir =
  match entries_of_stable ~ownership_root dir with
  | Error () -> Error "directory changed during inventory"
  | Ok names ->
    let rec validate = function
      | [] -> Ok ()
      | f :: rest ->
        (match owned_entry_kind ~ownership_root (Filename.concat dir f) with
         | Directory | Regular -> validate rest
         | Other ->
           Error
             (Printf.sprintf
                "%s is unavailable: inventory entries must be regular files or directories" f)
         | Unavailable -> Error (Printf.sprintf "%s is unavailable" f))
    in
    let files () =
      List.filter
        (fun f -> owned_entry_kind ~ownership_root (Filename.concat dir f) = Regular)
        names
    in
    let* () = validate names in
    let files = files () in
    select_executable ?boot ~identity_name ~dir_name:(Filename.basename identity_name) files
;;

(* A program is a name in programs/, never a host path. The machine reads the
   file into guest memory and masc_dos_peek reads guest memory back out, so a
   caller-supplied path would be an arbitrary host-file read. The inventory is
   the whole filesystem this lane can see; an operator puts a game there.

   The name may be a file (boots alone) or a directory (boots with its data
   files mounted). It cannot climb out: a separator or a dot segment is
   refused before it reaches the filesystem. *)
let escapes = Dos_lane.escapes

let left_inventory shown =
  Printf.sprintf "%s leaves the DOS inventory" shown
;;

let resolve_program ?boot ~base_path name =
  let root = programs_dir ~base_path in
  let trimmed = String.trim name in
  match boot with
  | Some b when escapes b ->
    Error (Printf.sprintf "boot %S is a file name inside the directory: no paths, drives, or leading dots" b)
  | Some _ | None ->
  if trimmed = "" then Error "name a program"
  else if escapes trimmed then
    Error
      (Printf.sprintf "%S is not a name in the inventory: no paths, drives, or leading dots"
         trimmed)
  else if not (Sys.file_exists (Filename.concat root trimmed)) then
    Error (Printf.sprintf "no program named %S: put it under the DOS inventory" trimmed)
  else
    match within ~root (Filename.concat root trimmed) with
    | None -> Error (left_inventory (Printf.sprintf "%S" trimmed))
    | Some path ->
      (match entry_kind path with
       | Unavailable -> Error "program is unavailable"
       | Other -> Error "program is unavailable: entry is not a regular file or directory"
       | Directory ->
        (* Each mounted file is read once, here. Reading the executable again
           while building the mount list would let a replacement landing
           between the two reads give the guest one image to run and a
           different one to open. *)
        let read_one f =
          match within ~root (Filename.concat path f) with
          | Some real ->
            (match read_regular_file ~ownership_root:root real with
             | Ok bytes -> Ok (f, bytes)
             | Error reason -> Error (Printf.sprintf "%s is unavailable: %s" f reason))
          | None -> Error (left_inventory (trimmed ^ "/" ^ f))
        in
        let rec gather acc = function
          | [] -> Ok (List.rev acc)
          | f :: rest ->
            (match read_one f with
             | Error e -> Error e
             | Ok pair -> gather (pair :: acc) rest)
        in
        (match executable_in ?boot ~identity_name:trimmed ~ownership_root:root path with
         | Error e -> Error e
         | Ok (exe, others) ->
           (match read_one exe with
            | Error e -> Error e
            | Ok (_, exe_bytes) ->
              Result.map
                (fun mounted ->
                  (* entries_of sorts, so the mount list keeps the order the
                     inventory is listed in. *)
                  ( exe
                  , exe_bytes
                  , List.sort
                      (fun (a, _) (b, _) -> String.compare a b)
                      ((exe, exe_bytes) :: mounted) ))
                (gather [] others)))
       | Regular when Option.is_some boot ->
        Error
          (Printf.sprintf "%s is one file, not a directory: boot names a file inside a game directory"
             trimmed)
       | Regular when not (is_program_name trimmed) ->
        (* The image is chosen by its bytes, but only a .exe or .com is a
           program: a data file named in the inventory would otherwise boot as
           a COM and run its bytes as instructions. The same test picks the
           executable inside a directory. *)
        Error
          (Printf.sprintf "%s is one file but not a .exe or .com, so it is not a program" trimmed)
       | Regular ->
        (* One file boots alone, and is mounted under its own name too — a
           program that opens itself (overlays, self-reading installers)
           finds it. *)
        (match read_regular_file ~ownership_root:root path with
         | Ok bytes -> Ok (trimmed, bytes, [ (trimmed, bytes) ])
         | Error reason -> Error (Printf.sprintf "%s is unavailable: %s" trimmed reason)))
;;

(* A directed handoff's Board mention wakes the next player. DOS MCP tool
   outcomes are observable through existing Patchbay signals. A refused
   mention does not fail the tool — the machine moved either way. *)
(* Announcements leave in the order the machine changed, without posting
   under the machine's lock. That lock is a stdlib Mutex and a board post can
   suspend its fiber (Eio mutexes, streams); another fiber on the same thread
   reaching Dos_lane then finds the lock held by its own thread, which raises.
   So [announce] -- which Dos_lane runs under its lock, in machine order --
   only queues the line, and [flush_announcements] posts the queue after the
   call returns. One Eio mutex lets one fiber drain at a time, so the queue's
   order is the board's order. Each line stays at the head of the queue until
   [Host.relay] returns, and [Eio.Mutex.use_ro] unlocks [posting] without
   poisoning it when a relay raises or is cancelled, so a line left behind by
   a failed drain goes out with the next one. *)
type announcement = { author : string; content : string }
let announcements : announcement Queue.t = Queue.create ()
let announcements_lock = Mutex.create ()
let posting = Eio.Mutex.create ()

let announce ~author content () =
  Mutex.protect announcements_lock (fun () -> Queue.push {author;content} announcements)
;;

let flush_announcements () =
  let peek () = Mutex.protect announcements_lock (fun () -> Queue.peek_opt announcements) in
  let pop () = Mutex.protect announcements_lock (fun () -> ignore (Queue.take_opt announcements)) in
  try
    Eio.Mutex.use_ro posting (fun () ->
      let rec drain () =
        match peek () with
        | None -> ()
        | Some {author;content} ->
          Host.relay ~author content;
          pop ();
          drain ()
      in
      drain ())
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | e ->
    Log.DosLog.warn "arcade relay: announcements wait for the next call: %s"
      (Printexc.to_string e)
;;

let after_announcing result =
  flush_announcements ();
  result
;;

(* The wire carries a boolean; the lane takes a variant, so every call site
   of [Dos_lane.load] and [Dos_lane.restore] states which of the two it means. *)
let previous_autosave_consent (field : bool Tool_defaults.field) args =
  let invalid = Error (field.key ^ " must be one boolean") in
  match args with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal name field.key) fields with
     | [] when not field.default -> Ok Dos_lane.Keep_previous_autosave
     | [] -> Error "discarding an autosave requires explicit consent"
     | [_, `Bool false] -> Ok Dos_lane.Keep_previous_autosave
     | [_, `Bool true] -> Ok Dos_lane.Discard_previous_autosave
     | _ -> invalid)
  | _ -> invalid
;;

let handle_load ~tool_name ~start_time ~base_path ~agent_name args =
  match Machine_controller_contract.program_to_load args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok None ->
    (* No name: the inventory, so the next call can name a program. Named
       here too: this is the first call a caller makes with nothing loaded,
       and an autosave is worth resuming rather than starting over. *)
    let autosave =
      autosave_slots_fields ~start_failure:(start_failure_on_current_autosave ~base_path)
        (lookup_autosave_slots ~base_path)
    in
    (match programs_available ~base_path with
     | Ok names ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:
           (`Assoc
             ([ ("programs_available", `List (List.map (fun n -> `String n) names)) ] @ autosave))
         ()
     | Error reason ->
       Log.DosLog.warn "masc_dos_load: the program inventory cannot be listed: %s" reason;
       read_failed ~tool_name ~start_time ~data:(reject_data_of_fields autosave)
         "DOS inventory is unavailable")
  | Ok (Some name) ->
    let boot =
      match get_string_opt args "boot" with
      | None -> None
      | Some b when String.trim b = "" -> None
      | Some b -> Some (String.trim b)
    in
    (match previous_autosave_consent Tool_defaults.Masc_dos_load.discard_previous_autosave args with
     | Error message -> reject ~tool_name ~start_time message
     | Ok previous_autosave ->
       match resolve_program ?boot ~base_path name with
       | Error message -> reject ~tool_name ~start_time message
       | Ok (program_name, program_bytes, files) ->
         let loaded =
           off_domain (fun () ->
             Dos_lane.load ~who:agent_name ~ledger_dir:(dos_dir ~base_path)
               ~saves_dir:(saves_dir ~base_path (String.trim name))
               ~checkpoint_dir:(checkpoints_dir ~base_path) ~previous_autosave
               ~program_name ~program_bytes ~files ~announce:ignore)
         in
         after_announcing
           (of_lane_load ~base_path ~extra:[ core_field ] ~tool_name ~start_time loaded))
;;

(* masc_dos_meta — the linked core identity is a read-only lane fact. It does
   not require a machine, activity admission, or a controller, so an operator
   can verify the emulator before loading a game. *)
let handle_meta ~tool_name ~start_time =
  Tool_result.make_ok ~tool_name ~start_time
    ~data:(`Assoc [ core_field ])
    ()
;;

(* [masc_dos_inventory] inspects only the operator-owned program inventory.
   It deliberately does not parse a game's executable or name any title: the
   response labels these bytes as base assets. DOS load applies persisted
   saves afterward, which can replace base contents or add mounted files.
   This read-only view does not claim to describe that effective mount set. *)
let unavailable_json name reason =
  `Assoc
    [ ("name", `String name)
    ; ("kind", `String "unavailable")
    ; ("reason", `String reason)
    ]
;;

let within_inventory_root ~root path =
  match Unix.realpath path with
  | real when String.equal real root
      || String.starts_with ~prefix:(root ^ Filename.dir_sep) real -> Some real
  | _ -> None
  | exception Unix.Unix_error _ -> None
;;

(* [real] is [root] or below it (see [within_inventory_root]); the root itself
   is not an entry of itself. *)
let inventory_relative ~root real =
  let prefix = String.length root + 1 in
  if String.length real <= prefix then Error "the held root is not one of its entries"
  else Fs_compat.owned_relative_path
      (String.split_on_char '/' (String.sub real prefix (String.length real - prefix)))
;;

let inventory_entry_kind inventory_root path =
  let root = Fs_compat.owned_inventory_root_path inventory_root in
  match within_inventory_root ~root path with
  | None -> Unavailable
  | Some real ->
    (match inventory_relative ~root real with
     | Error _ -> Unavailable
     | Ok relative ->
       (match Fs_compat.owned_inventory_entry_kind inventory_root relative with
        | Ok Unix.S_DIR -> Directory
        | Ok Unix.S_REG -> Regular
        | Ok (Unix.S_CHR) | Ok (Unix.S_BLK) | Ok (Unix.S_LNK) | Ok (Unix.S_FIFO) | Ok (Unix.S_SOCK) -> Other
        | Error _ -> Unavailable))
;;

let inventory_digest_json ~inventory_root ~shown_name real =
  let root = Fs_compat.owned_inventory_root_path inventory_root in
  match Result.bind (inventory_relative ~root real) (fun relative ->
      Fs_compat.owned_inventory_entry_digest inventory_root relative
      |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string) with
  | Ok inspected ->
    `Assoc
      [ ("name", `String shown_name)
      ; ("kind", `String "file")
      ; ("bytes", `Int inspected.snapshot.file_size)
      ; ("sha256", `String inspected.sha256)
      ]
  | Error _ -> unavailable_json shown_name "entry is unavailable"
;;

let inventory_file_json ~inventory_root ~programs_root ~parent path name =
  let shown_name = if parent = "" then name else parent ^ "/" ^ name in
  match within_inventory_root ~root:programs_root path with
  | None -> unavailable_json shown_name "entry leaves the DOS inventory"
  | Some real ->
    (match inventory_entry_kind inventory_root real with
     | Directory -> unavailable_json shown_name "entry is not a mounted file"
     | Other -> unavailable_json shown_name "entry is not a regular file"
     | Unavailable -> unavailable_json shown_name "entry is unavailable"
     | Regular -> inventory_digest_json ~inventory_root ~shown_name real)
;;

let inventory_program_json ?(before_read = fun _ -> ()) ?(after_read = fun _ -> ()) ~inventory_root ~programs_root name =
  let path = Filename.concat programs_root name in
  match within_inventory_root ~root:programs_root path with
  | None -> unavailable_json name "entry leaves the DOS inventory"
  | Some real ->
    (match inventory_entry_kind inventory_root real with
     | Unavailable -> unavailable_json name "entry is unavailable"
     | Other -> unavailable_json name "entry is not a regular file or directory"
     | Regular -> inventory_digest_json ~inventory_root ~shown_name:name real
     | Directory ->
       (match entries_of_stable ~inventory_root ~before_read ~after_read ~ownership_root:programs_root real with
        | Error () -> unavailable_json name "directory changed during inventory"
        | Ok names ->
          let executables =
            List.filter
              (fun file ->
                inventory_entry_kind inventory_root (Filename.concat real file) = Regular && is_program_name file)
              names
          in
          let default_boot =
            match select_executable ~identity_name:name ~dir_name:name executables with
            | Ok (file, _) -> Some file
            | Error _ -> None
          in
          let files =
            names
            |> List.filter (fun child -> inventory_entry_kind inventory_root (Filename.concat real child) <> Directory)
            |> List.map (fun child ->
                 inventory_file_json ~inventory_root ~programs_root ~parent:name (Filename.concat real child)
                   child)
          in
          `Assoc
            [ ("name", `String name)
            ; ("kind", `String "directory")
            ; ("asset_scope", `String "base_inventory")
            ; ("saved_overlay", `String "applied_on_load")
            ; ( "executable_candidates"
              , `List (List.map (fun file -> `String file) executables) )
            ; ( "default_boot"
              , match default_boot with Some file -> `String file | None -> `Null )
            ; ("files", `List files)
            ]))
;;

let handle_inventory_with_read_hooks ~before_program ~before_read ~after_read ~tool_name ~start_time ~base_path =
  let root = programs_dir ~base_path in
  try
    let result =
      off_domain (fun () ->
        if not (Sys.file_exists root) then Ok []
        else
          match Fs_compat.with_owned_inventory_root root (fun inventory_root ->
            let canonical = Fs_compat.owned_inventory_root_path inventory_root in
            match entries_of_stable ~inventory_root ~before_read ~after_read
                    ~ownership_root:canonical canonical with
            | Error () -> Error
                { Fs_compat.failure = Fs_compat.Filesystem_identity_changed {path=root};
                  close_failure = None }
            | Ok names ->
              before_program canonical;
              Ok (List.map
                (inventory_program_json ~before_read ~after_read ~inventory_root
                  ~programs_root:canonical) names)) with
          | Ok programs -> Ok programs
          | Error _ -> Error ())
    in
    (match result with
     | Ok programs ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:(`Assoc
           [ ("programs", `List programs)
           ; ("asset_scope", `String "base_inventory")
           ; ("saved_overlay", `String "applied_on_load")
           ])
         ()
     | Error () -> read_failed ~tool_name ~start_time "DOS inventory changed during enumeration")
  with
  | Sys_error _ -> read_failed ~tool_name ~start_time "DOS inventory is unavailable"
;;

let handle_inventory ~tool_name ~start_time ~base_path =
  handle_inventory_with_read_hooks ~before_program:(fun _ -> ()) ~before_read:(fun _ -> ()) ~after_read:(fun _ -> ())
    ~tool_name ~start_time ~base_path
;;

let handle_eject ~tool_name ~start_time ~agent_name _args =
  after_announcing
    (match
       off_domain (Dos_lane.eject ~who:agent_name ~announce:ignore)
     with
     | Ok () ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:(`Assoc [ ("ejected", `Bool true) ]) ()
     | Error error -> of_lane_error ~tool_name ~start_time error)
;;

(* [to] is parsed with the board's own agent-id rule, so a name that could
   never be mentioned -- "@liu-bei", "liu bei", "유비" -- is refused here. The
   controller would otherwise go to a name no caller has, nobody could move or
   eject the machine again, and the post meant to wake the next player would
   address no one. Host admission and the worker use the same normalized
   target, which the worker verifies before changing the controller. *)
let pass_target args = Machine_controller_contract.pass_target ~parse:Host.parse_controller args

(* The hand-off is also the wake-up: the board post names the next holder
   with @, which the board delivers to that Keeper as an explicit mention, so
   the player whose turn it is does not have to poll the machine to find out.
   A post is a message in their queue, not an obligation to answer. *)
(* Only the machine operation: the Keeper handoff owner keeps Auth admission
   until this returns, then flushes the queued Board announcements. *)
let pass_without_announcing ?(announce = announce) ~tool_name ~start_time ~base_path ~agent_name args =
  match pass_target args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok to_ ->
    let announce_handoff =
      match to_ with
      | Some next ->
        announce ~author:agent_name
          (Printf.sprintf "@%s 님 차례입니다. %s 님이 DOS 조종권을 넘겼습니다" next agent_name)
      | None -> ignore
    in
    of_lane ~base_path ~tool_name ~start_time
      (off_domain (fun () ->
         Dos_lane.pass ~who:agent_name ~to_ ~announce:announce_handoff))
;;

let handle_pass ~tool_name ~start_time ~base_path ~agent_name args =
  after_announcing (pass_without_announcing ~tool_name ~start_time ~base_path ~agent_name args)
;;

(* The screen as an image. A VGA game draws its menus as pixels -- 삼국지3's
   Korean menus are glyphs from its own font -- so frame_ascii shows where
   something is drawn but not what it says. Every surface that shows the frame
   as an image reads it here: the observation and the frame come from one
   locked read, and the PNG is encoded off the Eio domain. *)
type png_capture =
  { observation : Dos_lane.observation
  ; width : int
  ; height : int
  ; png : string
  }

type png_capture_error =
  | Lane of Dos_lane.error
  | Encode of string

let capture_png () =
  match off_domain Dos_lane.capture with
  | Error e -> Error (Lane e)
  | Ok (observation, ({ Dos_lane.width; height; rgb = _; watches_keys = _ } as frame)) ->
    (match Eio_guard.run_in_systhread ~label:"dos-png" (fun () -> png_of frame) with
     | Ok png -> Ok { observation; width; height; png }
     | Error message -> Error (Encode message))
;;

let png_fields ~width ~height ~png =
  [ ("media_type", `String "image/png")
  ; ("width", `Int width)
  ; ("height", `Int height)
  ; ("bytes", `Int (String.length png))
  ]
;;

let image_capture_failed ~tool_name ~start_time message =
  read_failed ~tool_name ~start_time ("DOS image capture failed: " ^ message)
;;

(* The worker returns PNG bytes beside the captured text observation. *)
(* [include_frame=false] answers from the machine state alone: a caller that
   only needs who holds the controller does not pay for a frame capture and
   PNG encode. [include_ints] adds the lane's recent INT-entry trail — the
   same view dosboot's --int-trace gives, read after the fact instead of
   streamed. *)
(* The trail read takes the lane's Stdlib.Mutex, so it must leave the Eio
   domain first -- same rule as every other lane call in this file. *)
let int_trail_field () = ("ints", off_domain Dos_lane.int_trail_json)

(* The mounted files, for a screen read that asks. A machine that resumed by
   itself after a restart, or that was handed over, gave its player no load or
   restore answer to read them from. *)
let asked_files args observation =
  if Tool_defaults.read get_bool args Tool_defaults.Masc_dos_screen.include_files
  then [ files_field observation ]
  else []
;;

let handle_screen ~tool_name ~start_time ~base_path args =
  let extra observation =
    asked_files args observation
    @
    if Tool_defaults.read get_bool args Tool_defaults.Masc_dos_screen.include_ints then int_trail_field () :: [ core_field ]
    else [ core_field ]
  in
  if not (Tool_defaults.read get_bool args Tool_defaults.Masc_dos_screen.include_frame)
  then
    match off_domain Dos_lane.screen with
    | Ok observation ->
      of_lane ~base_path ~tool_name ~start_time ~extra:(extra observation) (Ok observation)
    | Error error -> of_lane ~base_path ~tool_name ~start_time (Error error)
  else
    match capture_png () with
    | Error (Lane error) -> of_lane ~base_path ~tool_name ~start_time (Error error)
    | Error (Encode message) -> image_capture_failed ~tool_name ~start_time message
    | Ok { observation; width; height; png } ->
      of_lane ~base_path ~tool_name ~start_time
        ~extra:(png_fields ~width ~height ~png @ extra observation)
        ~png
        (Ok observation)
;;

let given args name =
  match args with
  | `Assoc fields -> List.mem_assoc name fields
  | _ -> false
;;

let handle_step ~tool_name ~start_time ~base_path ~who args =
  after_announcing @@
  of_lane_run ~base_path ~tool_name ~start_time
    (off_domain @@ fun () ->
     match get_int_opt args "frames", List.find_opt (given args) [ "steps"; "until_ready" ] with
     | Some _, Some other ->
       Error (Dos_lane.Invalid_request ("frames says how long the call runs, so " ^ other ^ " cannot be beside it"))
     | Some frames, None -> Dos_lane.step_frames ~who ~frames
     | None, _ ->
       Dos_lane.step ~who
         ~steps:(Tool_defaults.read get_int args Tool_defaults.Masc_dos_step.steps)
         ~until_ready:(Tool_defaults.read get_bool args Tool_defaults.Masc_dos_step.until_ready))
;;

(* How a press call wants its keys: [hold_frames] makes it one that lasts a
   while, and [frames] and [sequence] say nothing without it. *)
type pressing =
  | Until_ready
  | Timed of Dos_lane.timed

let pressing args =
  match get_int_opt args "hold_frames" with
  | Some hold_frames ->
    Ok
      (Timed
         { hold_frames
         ; frames = Tool_defaults.read get_int args Tool_defaults.Masc_dos_press.frames
         ; sequence = Tool_defaults.read get_bool args Tool_defaults.Masc_dos_press.sequence
         })
  | None ->
    (match List.find_opt (given args) [ "frames"; "sequence" ] with
     | Some name -> Error (Dos_lane.Invalid_request (name ^ " needs hold_frames beside it"))
     | None -> Ok Until_ready)
;;

let handle_press ~tool_name ~start_time ~base_path ~who args =
  let hold_id = get_string_opt args "hold_id" in
  let result =
    (off_domain @@ fun () ->
      let keys = get_string_list args "keys" in
      let steps = Tool_defaults.read get_int args Tool_defaults.Masc_dos_press.steps in
      let until_ready = Tool_defaults.read get_bool args Tool_defaults.Masc_dos_press.until_ready in
      let* press = pressing args in
      match press, get_string_opt args "expected_program", hold_id with
      | Until_ready, None, Some id when keys = [] ->
        (match args with
         | `Assoc fields when List.assoc_opt "keys" fields = Some (`List [])
                              && List.for_all (fun (k, _) -> k = "keys" || k = "hold_id") fields ->
           Dos_lane.release_hold ~who ~hold_id:id
         | _ -> Error (Dos_lane.Invalid_request "release needs only keys=[] and hold_id"))
      | Until_ready, (None | Some _), Some _ ->
        Error (Dos_lane.Invalid_request "hold_id needs a timed press or keys=[] for release")
      | Until_ready, None, None -> Dos_lane.press ~who ~keys ~steps ~until_ready
      | Until_ready, Some saves_name, None ->
        Dos_lane.press_into ~saves_name ~who ~keys ~steps ~until_ready
      | Timed timed, None, _ -> Dos_lane.press_timed ?hold_id ~who ~keys timed
      | Timed timed, Some saves_name, _ -> Dos_lane.press_timed_into ?hold_id ~saves_name ~who ~keys timed)
  in
  let extra =
    match hold_id, result with
    | Some id, Ok _ -> [ "hold_id", `String id ]
    | None, _ | Some _, Error _ -> []
  in
  after_announcing (of_lane_run ~extra ~base_path ~tool_name ~start_time result)
;;

(* [masc_dos_press] for a caller that chose the keys from what one program
   means by them (the masc pad): they go in only while that program is still
   the one loaded. *)
let press_into ~tool_name ~start_time ~base_path ~who ~saves_name ~keys =
  after_announcing @@
  of_lane_run ~base_path ~tool_name ~start_time
    (off_domain @@ fun () -> Dos_lane.press_into ~saves_name ~who ~keys ~steps:Tool_defaults.Masc_dos_press.steps.default
         ~until_ready:Tool_defaults.Masc_dos_press.until_ready.default)
;;

let handle_click ~tool_name ~start_time ~base_path ~who args =
  after_announcing @@
  of_lane_run ~base_path ~tool_name ~start_time
    (off_domain @@ fun () -> Dos_lane.click ~who
       ~x:(get_int args "x" 0)
       ~y:(get_int args "y" 0)
       ~buttons:(Tool_defaults.read get_int args Tool_defaults.Masc_dos_click.buttons)
       ~steps:(Tool_defaults.read get_int args Tool_defaults.Masc_dos_click.steps))
;;

let handle_type ~tool_name ~start_time ~base_path ~who args =
  after_announcing @@
  of_lane_run ~base_path ~tool_name ~start_time
    (off_domain @@ fun () -> Dos_lane.type_text ~who ~text:(get_string args "text" "")
       ~steps:(Tool_defaults.read get_int args Tool_defaults.Masc_dos_type.steps)
       ~until_ready:(Tool_defaults.read get_bool args Tool_defaults.Masc_dos_type.until_ready))
;;

(* Addresses arrive as hex strings ("b8000", "0xB8000"), as the schema says
   and as memory is talked about. A number is read as hex too: "255" is 0x255.
   Anything that is not hex digits, or is too long to be an address, is
   refused by what the caller wrote, not by a stand-in number. *)
let max_address_digits = 8

let parse_address text =
  let lowered = String.lowercase_ascii (String.trim text) in
  let digits =
    if String.starts_with ~prefix:"0x" lowered then
      String.sub lowered 2 (String.length lowered - 2)
    else lowered
  in
  let is_hex_digit = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false in
  if digits = "" || String.length digits > max_address_digits
     || not (String.for_all is_hex_digit digits)
  then
    Error
      (Printf.sprintf
         "address %S is not hex: write the physical address as hex digits, such as b8000 or 0xB8000"
         text)
  else
    Dos_lane.address_of_int (int_of_string ("0x" ^ digits))
    |> Result.map_error Dos_lane.error_to_string
;;

let handle_peek ~tool_name ~start_time ~base_path args =
  match parse_address (get_string args "address" "") with
  | Error message -> reject ~tool_name ~start_time message
  | Ok address ->
    (match off_domain (fun () -> Dos_lane.peek ~address ~length:(Tool_defaults.read get_int args Tool_defaults.Masc_dos_peek.length)) with
     | Ok hex ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:
           (`Assoc
             [ ("address", `String (Printf.sprintf "%05x" (Dos_lane.address_to_int address)))
             ; ("hex", `String hex)
             ])
         ()
     | Error Dos_lane.No_machine -> no_machine ~extra:[] ~base_path ~tool_name ~start_time
     | Error
         (( Dos_lane.Activity_disabled
          | Dos_lane.Activity_unobserved
          | Dos_lane.Invalid_request _
          | Dos_lane.Unreadable _
          | Dos_lane.Held_by _
          | Dos_lane.Guest_fault _
          | Dos_lane.Mark_gone _
          | Dos_lane.Unsaveable _
          | Dos_lane.Checkpoint_refused _
          | Dos_lane.Other_program _
          | Dos_lane.Would_discard_previous_autosave _
          | Dos_lane.No_room _ ) as error) ->
       of_lane_error ~tool_name ~start_time error)
;;

(* ---------- checkpoints ---------- *)

let slot_field slot = ("slot", `String (Machine_checkpoint.slot_to_string slot))

(* What the save replaced, when it replaced something: the caller finds out
   that a name it reused held a different game. *)
let replaced_fields = function
  | Dos_lane.Fresh_slot -> []
  | Dos_lane.Replaced status -> [ ("replaced", `Assoc (checkpoint_status_fields status)) ]
  | Dos_lane.Replaced_unreadable reason ->
    [ ("replaced", `Assoc [ ("unreadable", `String reason) ]) ]
;;

let handle_save ~tool_name ~start_time ~base_path ~slot_cap ~who args =
  match Machine_checkpoint.slot_of_arguments ~default:Tool_defaults.Masc_dos_save.slot.default args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok slot ->
    (match Dos_lane.callers_own slot with
     | None ->
       reject ~tool_name ~start_time
         (Printf.sprintf
            "%s is written by the lane after each call that runs the guest, so a save cannot \
             take it: save under another name"
            (Machine_checkpoint.slot_to_string slot))
     | Some named ->
       (match
          off_domain (fun () ->
            Dos_lane.save ~who ~dir:(checkpoints_dir ~base_path) ~slot:named ~cap:slot_cap)
        with
        | Ok (observation, replaced) ->
          of_lane ~base_path ~extra:(slot_field slot :: replaced_fields replaced) ~tool_name
            ~start_time (Ok observation)
        | Error error -> of_lane ~base_path ~tool_name ~start_time (Error error)))
;;

(* What the delete removed: the caller finds out what it gave up. *)
let deleted_fields = function
  | Dos_lane.Deleted status -> [ ("deleted_checkpoint", `Assoc (checkpoint_status_fields status)) ]
  | Dos_lane.Deleted_unreadable reason ->
    [ ("deleted_checkpoint", `Assoc [ ("unreadable", `String reason) ]) ]
;;

(* Removes one named slot, whatever its file holds, to make room under the
   cap a save past it names. A delete has no default slot: it names the one
   it removes. The lane's own two slots are refused like a save to them. *)
let handle_delete ~tool_name ~start_time ~base_path ~who args =
  match Machine_checkpoint.slot_to_remove_of_arguments args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok slot ->
    (match Dos_lane.callers_own slot with
     | None ->
       reject ~tool_name ~start_time
         (Printf.sprintf
            "%s is written by the lane itself, which keeps the running game there, so a delete \
             cannot take it"
            (Machine_checkpoint.slot_to_string slot))
     | Some named ->
       (match
          off_domain (fun () -> Dos_lane.delete ~who ~dir:(checkpoints_dir ~base_path) ~slot:named)
        with
        | Ok deleted ->
          Tool_result.make_ok ~tool_name ~start_time
            ~data:
              (`Assoc
                  (("deleted", `String (Machine_checkpoint.slot_to_string slot))
                   :: deleted_fields deleted))
            ()
        | Error (Machine_checkpoint.Nothing_saved _ as e) ->
          reject ~tool_name ~start_time (Machine_checkpoint.removal_error_to_string e)
        | Error (Machine_checkpoint.Not_removed _ as e) ->
          Tool_result.make_err ~tool_name ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Proven_pre_effect ~start_time
            (Machine_checkpoint.removal_error_to_string e)))
;;

let listed_json (l : Machine_checkpoint.listed) =
  `Assoc
    ([ slot_field l.slot
     ; ("bytes", `Int l.size)
     ; ("mtime", `String (Time_codec.rfc3339_of_unix l.modified))
     ]
     @
     match l.header with
     | Ok h ->
       [ ("machine", `String (Machine_checkpoint.machine_to_string h.machine))
       ; ("format", `Int h.format)
       ; ("core", `String h.core)
       ]
     | Error e -> [ ("unreadable", `String (Machine_checkpoint.error_to_string e)) ])
;;

let next_cursor_field = function
  | None -> []
  | Some position ->
    [ ( "next_cursor"
      , `String (Machine_checkpoint.cursor_of_position ~machine:Machine_checkpoint.Dos position) )
    ]
;;

(* No slot lists them, the way masc_dos_load with no program lists the
   inventory: restoring a default name could replace a game in progress
   with one nobody meant. The list comes a page at a time, newest first.
   The arguments are read once, by the parser every machine shares, so a
   listing field beside a slot or a restore field without one is refused
   rather than dropped. *)
let handle_restore ~tool_name ~start_time ~base_path ~agent_name args =
  let dir = checkpoints_dir ~base_path in
  match Machine_controller_contract.restore_call args with
  | Error message -> reject ~tool_name ~start_time message
  | Ok (Machine_checkpoint.List_slots listing) ->
    (match off_domain (fun () -> Dos_lane.checkpoints listing ~dir) with
     | Ok { Machine_checkpoint.rows; next } ->
       Tool_result.make_ok ~tool_name ~start_time
         ~data:
           (`Assoc
             ([ ("checkpoints", `List (List.map listed_json rows))
              ; ("checkpoint_format", `Int Dos_lane.checkpoint_format)
              ]
              @ next_cursor_field next))
         ()
     | Error e -> of_lane ~base_path ~tool_name ~start_time (Error e))
  | Ok (Machine_checkpoint.Restore slot) ->
    match previous_autosave_consent Tool_defaults.Masc_dos_restore.discard_previous_autosave args with
    | Error message -> reject ~tool_name ~start_time message
    | Ok previous_autosave ->
      let restored =
        off_domain (fun () ->
          Dos_lane.restore ~who:agent_name ~dir ~slot
            ~previous_autosave ~ledger_dir:(dos_dir ~base_path)
            ~saves_dir_of:(saves_dir ~base_path) ~announce:ignore)
      in
      let mounted =
        match restored with
        | Ok observation -> [ files_field observation ]
        | Error _ -> []
      in
      after_announcing
        (of_lane ~base_path ~extra:(mounted @ [ slot_field slot; core_field ]) ~tool_name
           ~start_time restored)
;;

(* A worker's first act: the machine the autosave holds, back where the last
   process left it, with the controller free. The lane puts a resume and a
   failed one on its activity feed; a failure is also kept for the no-machine
   answer, and the log line is for an operator reading the worker's own
   output. *)
let resume_autosave ~base_path =
  let resumed =
    off_domain (fun () ->
      Dos_lane.resume_autosave ~dir:(checkpoints_dir ~base_path) ~ledger_dir:(dos_dir ~base_path)
        ~saves_dir_of:(saves_dir ~base_path))
  in
  let failed reason =
    Atomic.set start_failure (Some { reason; tried = autosave_identity ~base_path });
    Log.DosLog.warn "masc_dos the autosave was not resumed: %s" reason
  in
  (match resumed with
   | Dos_lane.Resumed o ->
     Atomic.set start_failure None;
     Log.DosLog.info "masc_dos resumed the autosave at %d steps" o.Dos_lane.steps
   | Dos_lane.Not_resumed error -> failed (Dos_lane.error_to_string error)
   | Dos_lane.Resume_raised exn -> failed ("the restore raised " ^ exn)
   | Dos_lane.Nothing_to_resume | Dos_lane.Machine_loaded -> Atomic.set start_failure None);
  resumed
;;

let dispatch ~base_path ~slot_cap ~agent ~(tool : Machine_controller_contract.dos_tool) ~arguments =
  let module C = Machine_controller_contract in
  let tool_name = C.dos_tool_name tool
  and start_time = Tool_timing.start () in
  match tool with
  | C.Dos_load -> handle_load ~tool_name ~start_time ~base_path ~agent_name:agent arguments
  | C.Dos_eject -> handle_eject ~tool_name ~start_time ~agent_name:agent arguments
  | C.Dos_pass -> handle_pass ~tool_name ~start_time ~base_path ~agent_name:agent arguments
  | C.Dos_meta -> handle_meta ~tool_name ~start_time
  | C.Dos_inventory -> handle_inventory ~tool_name ~start_time ~base_path
  | C.Dos_step -> handle_step ~tool_name ~start_time ~base_path ~who:agent arguments
  | C.Dos_press -> handle_press ~tool_name ~start_time ~base_path ~who:agent arguments
  | C.Dos_click -> handle_click ~tool_name ~start_time ~base_path ~who:agent arguments
  | C.Dos_type -> handle_type ~tool_name ~start_time ~base_path ~who:agent arguments
  | C.Dos_peek -> handle_peek ~tool_name ~start_time ~base_path arguments
  | C.Dos_save -> handle_save ~tool_name ~start_time ~base_path ~slot_cap ~who:agent arguments
  | C.Dos_delete -> handle_delete ~tool_name ~start_time ~base_path ~who:agent arguments
  | C.Dos_restore -> handle_restore ~tool_name ~start_time ~base_path ~agent_name:agent arguments
  | C.Dos_screen -> handle_screen ~tool_name ~start_time ~base_path arguments


end
