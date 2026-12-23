[@@@warning "-9-40-41-42-26-27-32-33-34-35-37-39-60-66-67-69-70"]

(* Scratch: the old lane and the new one over the same calls, with the same luck
   on the disk. *)

(* ---- the disk's luck, by deed ---- *)

type fate = Works | Fails of bool | Raises of bool

type luck = { copy : fate; write : fate; set : fate; drop : fate }

let kind = { copy = Works; write = Works; set = Works; drop = Works }
let luck = ref kind

exception Broken of string

let tried fate name act =
  match fate with
  | Works -> act ()
  | Fails landed -> if landed then ignore (act ()); Error (name ^ " failed")
  | Raises landed -> if landed then ignore (act ()); raise (Broken name)

let mark_name = "autosave.current"

module Fs_compat = struct
  include Fs_compat
  let save_file_atomic path text =
    if String.equal (Filename.basename path) mark_name
    then tried !luck.set "set" (fun () -> Fs_compat.save_file_atomic path text)
    else Fs_compat.save_file_atomic path text
end

module Machine_checkpoint = struct
  include Machine_checkpoint
  let copy ~dir ~from ~to_ = tried !luck.copy "copy" (fun () -> Machine_checkpoint.copy ~dir ~from ~to_)
  let write ~dir slot header ~meta ~machine_bytes =
    let act () = Machine_checkpoint.write ~dir slot header ~meta ~machine_bytes in
    if String.equal (slot_to_string slot) "autosave" then tried !luck.write "write" act else act ()
end

module Unix = struct
  include Unix
  let unlink path =
    if String.equal (Filename.basename path) mark_name
    then begin
      match tried !luck.drop "drop" (fun () -> Ok (Unix.unlink path)) with
      | Ok () -> ()
      | Error _ -> raise (Unix_error (EACCES, "unlink", "the mark"))
      | exception Unix_error (ENOENT, a, b) when !luck.drop <> Works -> raise (Unix_error (EACCES, "unlink", "the mark"))
    end
    else Unix.unlink path
end

module Old = struct
(* The workspace DOS machine and its input ledger. See dos_lane.mli. *)

module Pad = Machine_pad_laws

type observation = {
  steps : int;
  video_mode : int;
  width : int;
  height : int;
  cs : int;
  ip : int;
  psp : int;
  exited : bool;
  exit_code : int;
  halted : bool;
  waiting_for_key : bool;
  ticks : int;
  screen_text : string;
  frame_nonblack : int;
  frame_ascii : string;
  program : string option;
  saves_name : string option;
  controller : string option;
  files : string list;
}

type entry = { at_step : int; who : string; key_name : string }

type autosave_status = { program : string; steps : int; saved_by : string; mtime : float }

type autosave_lookup =
  | No_autosave
  | Autosave of autosave_status
  | Autosave_unreadable of string

(* What a slot holds, as far as it can be said: its status, or that the file
   is there and will not read. *)
type held_autosave =
  | Held of autosave_status
  | Held_unreadable of string

(* A new incarnation's first autosave copies the autosave to the
   previous-autosave slot, so it replaces what that slot held. A load, or a
   restore of a named slot, starts such an incarnation: it is the act that
   discards the previous autosave, and it is the consent for that act that is
   asked for. With no previous autosave nothing is discarded: the autosave
   moves to the slot and survives there. A restore of either autosave slot
   discards nothing and is not asked ([check_restore_consent]). *)
type previous_autosave_consent =
  | Keep_previous_autosave
  | Discard_previous_autosave

(* Both files a start would touch: [previous] is what it would discard and
   [current] is what moves into its place. *)
type discard =
  { previous : held_autosave
  ; current : held_autosave
  }

type error =
  | Activity_disabled
  | Activity_unobserved
  | No_machine
  | Invalid_request of string
  | Unreadable of string
  | Held_by of string
  | Guest_fault of string
  | Unsaveable of string
  | Checkpoint_refused of Machine_checkpoint.error
  | Other_program of { expected : string; loaded : string }
  | Would_discard_previous_autosave of discard
  | No_room of Machine_checkpoint.no_room

let error_to_string = function
  | Activity_disabled -> "machines.dos is off; enable it before new machine work"
  | Activity_unobserved -> "Machine activity configuration is unavailable"
  | No_machine -> "no DOS machine is loaded"
  | Invalid_request message -> message
  | Unreadable message -> message
  | Held_by holder ->
    Printf.sprintf
      "%s holds the controller, so nothing was done: wait until they pass it with \
       masc_dos_pass. masc_dos_screen needs no controller"
      holder
  | Guest_fault message ->
    "the program ran something this machine does not implement, and stopped there: "
    ^ message
  | Unsaveable message -> "the machine cannot be checkpointed right now, so nothing was written: " ^ message
  | Checkpoint_refused e -> Machine_checkpoint.error_to_string e
  | Other_program { expected; loaded } ->
    Printf.sprintf "%s is loaded now, not %s, so nothing was pressed" loaded expected
  | Would_discard_previous_autosave { previous = Held s; current = _ } ->
    Printf.sprintf
      "the previous autosave (%s, %d steps, saved by %s) would be replaced, so nothing was done"
      s.program s.steps s.saved_by
  | Would_discard_previous_autosave { previous = Held_unreadable reason; current = _ } ->
    Printf.sprintf
      "the previous autosave file cannot be read (%s) and would be replaced, so nothing was done"
      reason
  | No_room (Machine_checkpoint.Full ({ kept; cap } as full)) ->
    Printf.sprintf
      "%d named slots are saved and this machine keeps %d, so nothing was written: save over \
       a name already kept, or delete %d of them with masc_dos_delete (masc_dos_restore with \
       no slot lists them)"
      kept (cap :> int) (Machine_checkpoint.to_free full)
  | No_room (Machine_checkpoint.Uncounted message) ->
    "the saved slots cannot be counted, so nothing was written: " ^ message
;;

open Result.Syntax
let activity_observer : (unit -> Machine_configuration.activity) option Atomic.t = Atomic.make None
let install_activity_observer observer = Atomic.set activity_observer observer
let activity () = match Atomic.get activity_observer with
  | None -> Machine_configuration.Unobserved
  | Some observe -> observe ()
let require_activity () = match activity () with
  | Machine_configuration.Enabled -> Ok ()
  | Disabled -> Error Activity_disabled
  | Unobserved -> Error Activity_unobserved

(* A call consumes at most this many machine execution steps, including
   idle waits. Actual guest instruction counts are reported separately. *)
let max_steps_per_call = 4_000_000

(* A DOS program reaches its title screen in its own time. This is the budget
   for getting there; the load stops earlier if the program asks for a key. *)
let boot_steps = 6_000

let peek_max_bytes = 256

(* How many keys one call may name. The ceiling above bounds the machine's
   time, but not a call's work: a program that has exited runs no
   instructions, so without this a 100,000-character masc_dos_type would
   still walk 100,000 keys and write 100,000 ledger lines. A DOS program asks
   for a name, a number or a path. config/tools/masc_dos_press.toml and
   masc_dos_type.toml declare the same two numbers to the caller. *)
let max_keys_per_call = 64
let max_text_length = 256

(* ---------- which core ---------- *)

type core = {
  source_digest : string;
  pinned_source_digest : string;
  matches_pin : bool;
}
[@@deriving yojson]

(* The digest ocaml-dos reports for the sources at OCAML_DOS_SHA in
   scripts/opam-pin-external-deps.sh. Bump the two together: CI links the
   pinned core, and test_dos_tools checks that the linked digest equals this
   one, so a SHA bumped alone turns that test red with the new digest in its
   message. Read the digest of a commit from its build:
   _build/default/lib/identity/dos_core_identity.ml. *)
let pinned_core_source_digest = "17d36f9828b6651e8c8d1ccb4e6ee2f5"

let core =
  { source_digest = Dos_core_identity.source_digest
  ; pinned_source_digest = pinned_core_source_digest
  ; matches_pin = String.equal Dos_core_identity.source_digest pinned_core_source_digest
  }

(* What the autosave at the end of a call did. [Not_attempted] is the value a
   [ran] starts with, and the one a program that has exited keeps: there is
   nothing left to resume. *)
type autosave =
  | Not_attempted
  | Autosaved
  | Autosave_failed of string

type ran = {
  steps_run : int;
  instructions_run : int;
  elapsed_cycles : int;
  settled : bool;
  input_requests : int;
  keys_pressed : int;
  unsaved : string list;
  autosave : autosave;
}

(* How a load's boot ended. The machine is installed and the loader holds the
   controller either way, so a guest fault during boot is a result, not an
   error: an error tells the caller nothing was loaded. *)
type boot_fault =
  | Unimplemented_instruction of string
  | Core_exception of string

type boot =
  | Booted of ran
  | Boot_faulted of boot_fault

(* What a manual save found in its slot. Reads like [autosave_lookup]: a file
   that is there and will not read is its own answer. *)
type replaced =
  | Fresh_slot
  | Replaced of autosave_status
  | Replaced_unreadable of string

(* How far the machine runs between two screen readings. Measured on ZZT: the
   repaint that follows a key finishes inside one of these. *)
let settle_chunk = 300

(* How many of those readings must find the keyboard polled and empty, with no
   new screen since the first of them, before a call hands the screen back as
   settled. Measured on 삼국지3 with tools/dos_settle_replay over 1,116 replayed
   keys: the game polls the keyboard over a still message and then goes on by
   itself, after six readings or after twenty to twenty-two. Eight stopped
   in front of the next screen for 6.1% of the keys that came to rest;
   twenty-four, two readings past the longest pause seen, for 0.8%. The cost
   is a screen that keeps moving: 8.4% of keys, against 3.9%, run to the
   call's step budget and come back unsettled. *)
let rest_readings = 2

type sound_clip = { origin : int; first_sample : int; rate : int; pcm : string }

type recorder = sound_clip Machine_pcm.t

type machine = {
  m : Dos_machine.t;
  mutable steps : int;
  program : string;
  ledger_path : string;
  mutable entries : entry list;  (* newest first *)
  saves_dir : string;
  checkpoint_dir : string;
      (* Where this machine's autosave goes: the directory [save] and
         [restore] read named checkpoints from. *)
  kept : (string, string) Hashtbl.t;
      (* DOS name -> the contents last known to be on disk, either in the
         inventory or in [saves_dir]. A file whose mounted contents differ
         from this is one the program wrote since. *)
  mutable controller : string option;
      (* Who may move this machine's time. See [with_control]. *)
  incarnation : string;
      (* A fresh identity per load: an observer holding an older one knows
         the machine it read was replaced, even when the step count is back
         where it was. *)
  mutable previous_kept : bool;
      (* Whether the autosave this machine finds needs no keeping. A loaded
         machine, or one restored from a named slot or the previous autosave,
         starts false: its first autosave finds a file another history wrote,
         and [autosave_after] copies it to [autosave_prev_slot] before it
         writes. Once the copy is on disk this is true and it is not made
         again, even if the write that follows fails: a second copy would put
         this machine's own history over the one it was keeping. A machine
         restored from the autosave starts true: that file is the last save of
         the history it carries on ([previous_kept_on_restore]). Every write
         with this true is this history replacing its own last save. *)
  mutable resume_marked : bool;
      (* Whether this incarnation wrote the resume mark since it last removed
         it, so a successful autosave writes the mark once, not on every call.
         See [resume_mark_path]. *)
  sound : recorder;
      (* Made with the machine by [attach_observers]: a load, a restore and an
         eject each start a new incarnation, and none carries samples over. *)
}

let state : machine option ref = ref None
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

type change_mark = { count : int; incarnation : string }

(* The machine change counter a spectator compares against, one per process,
   written only while holding [lock]. It is not [steps]: a guest fault raises
   out of the core before [steps] moves, so a faulting run can leave [steps]
   where it was while the attempt still happened. [running] marks every
   completed run, including a guest fault, in one place. A call refused
   before running leaves the count alone. A load also marks when it installs
   the new machine, an eject marks when it drops it, and nothing resets the
   count, so one value never names two screens while the server runs.

   [published] also records when a run holds the lock. A spectator may answer
   unchanged from a Stable mark, but a Running mark must wait for the final
   frame even when its count matches [since]. *)
let change_count = ref 0
type 'mark publication = 'mark Machine_live_publication.t =
  | No_screen
  | Stable of 'mark
  | Running of 'mark
type published_state = change_mark publication
let published : published_state Atomic.t = Atomic.make No_screen

let publish make =
  Atomic.set published
    (match !state with
     | None -> No_screen
     | Some st -> make { count = !change_count; incarnation = st.incarnation })
;;

let publish_stable () = publish (fun mark -> Stable mark)
let publish_running () = publish (fun mark -> Running mark)
let mark_change () = incr change_count; publish_stable ()
let current_publication () = Atomic.get published

(* A short spectator feed of what a Keeper did to this Lane -- one line per
   call -- not the replay ledger on [machine.entries], which only presses
   belong to and which a checkpoint replays for continuity.

   Read lock-free, like [published]: [with_control]/[with_machine] hold
   [lock] for the emulation itself, not just a state swap -- up to
   [max_steps_per_call] (about 170ms, this file's own measurement) -- and the
   live HTTP route reads this from the fast path that answers without a
   locked read at all, on the server's main fiber. A [Mutex.protect] there
   could stall on a press or step in flight; [Atomic.get] cannot.

   Written only from call sites that already hold [lock], same as
   [published]'s writes, so the two are never torn relative to each other.
   Capped by {!Machine_action_feed.push} rather than kept whole. It outlives an
   eject on purpose -- "who ejected it" is itself an answer a spectator
   watching the screen go blank wants -- and is never otherwise reset: a load
   or restore is one more line on the same feed, not a new one, so the
   Lane's timeline reads as continuous. *)
let activity_feed : Machine_action_feed.entry list Atomic.t = Atomic.make []

let note_activity ~who action =
  Atomic.set activity_feed
    (Machine_action_feed.push { Machine_action_feed.at = Time_compat.now (); who; action } (Atomic.get activity_feed))
;;

let recent_activity () = Atomic.get activity_feed

(* ---------- INT 진입 흔적 ----------

   코어의 on_int 관찰자(ocaml-dos #243)가 게스트의 INT 진입마다 남기는
   고정 길이 흔적. 어떤 INT 에서 길이 갈렸는지가 레인 안에서만 재현되는
   결함을 잡는 관측의 마지막 조각이다 — dosboot 의 --int-trace 는 명령
   흐름을 지켜보지만, 레인은 자기 실행 반복(run_until) 안에서 같은 것을
   볼 수 없어 이 훅으로 같은 시야를 얻는다. 계기: 대항해시대2 한국
   재발매(1999) 가 같은 코어와 같은 파일로 dosboot 에서는 타이틀까지
   가는데 레인에서만 OPEN.EXE 의 디스크에러 길로 빠지는 발산(2026-11-22
   조사, 재현 절차는 그날의 handoff 기록).

   [lock] 안에서만 쓴다 — 기계는 오직 레인 호출로만 돌고 on_int 는 그
   호출 안에서만 울린다. 읽기([masc_dos_screen] include_ints)도 같은
   잠금 아래다. 흔적은 eject 도 살아남는다: 실패 직후의 관측이 목적이고
   "비어 있던 화면이 왜 비었는가"는 직전 기계의 마지막 호출이 대답한다. *)
type int_entry = { int_vector : int; int_ax : int; int_bx : int; int_cx : int; int_dx : int }

let int_trail_length = 64
let int_trail : int_entry option array = Array.make int_trail_length None
let int_trail_next = ref 0
let int_trail_count = ref 0

let record_int ~vector ~ax ~bx ~cx ~dx =
  Array.set int_trail !int_trail_next
    (Some { int_vector = vector; int_ax = ax; int_bx = bx; int_cx = cx; int_dx = dx });
  int_trail_next := (!int_trail_next + 1) mod int_trail_length;
  if !int_trail_count < int_trail_length then incr int_trail_count
;;

(* 오래된 것부터. 고정 길이 링의 [Some] 칸만 모은다 — [count] 는 채운
   칸 수와 같아 전체 함수다. *)
let recent_ints () =
  let start = (!int_trail_next - !int_trail_count + int_trail_length) mod int_trail_length in
  List.filter_map
    (fun i -> int_trail.((start + i) mod int_trail_length))
    (List.init !int_trail_count Fun.id)
;;

let recent_ints_json () =
  `List
    (List.map
       (fun e ->
          `Assoc
            [ ("vector", `Int e.int_vector)
            ; ("ax", `Int e.int_ax)
            ; ("bx", `Int e.int_bx)
            ; ("cx", `Int e.int_cx)
            ; ("dx", `Int e.int_dx) ])
       (recent_ints ()))
;;

(* 스냅숏은 관찰자도 소리도 싣지 않으므로 기계가 만들어지는 두 지점 — 로드의
   [Dos_machine.create] 와 복원의 [Dos_snapshot.restore] — 에서 각각 단다.
   소리는 그때의 사이클을 표본 0 의 자리로 삼는다(Dos_audio.create ~start).
   표본은 기계가 간 길을 바꾸지 않는다. *)
let attach_observers m =
  Dos_machine.on_int m record_int;
  Dos_machine.start_audio m ~rate:Dos_audio.opl2_rate;
  let origin = Cpu86.cycles (Dos_machine.cpu_of m) in
  Machine_pcm.create ~clip:(fun ~first_sample ~pcm ->
    { origin; first_sample; rate = Dos_audio.opl2_rate; pcm })

(* The most samples one observation can carry, from the worker's reply limit.
   [Some n] with [n <= 0] drops every waiting sample. [None] keeps every
   waiting sample. *)
let sound_keep : int option Atomic.t = Atomic.make None
let install_sound_keep keep = Atomic.set sound_keep keep

let record_sound st =
  match Dos_machine.take_audio st.m with
  | Some pcm -> Machine_pcm.record st.sound ~keep:(Atomic.get sound_keep) pcm
  | None -> invalid_arg "Dos_lane: a machine's sound starts when the machine is made"

let seal_sound st ~count = Machine_pcm.seal st.sound ~count

(* 도구 스레드가 부르는 읽기 입구. 기록은 레인 잠금 안에서만 일어나므로
   읽기도 같은 잠금을 짧게 잡는다 — 잠금 없이 읽으면 진행 중인 실행의
   링 쓰기와 경합한다. 잠금을 이미 잡은 경로에서 부르면 안 된다. *)
let int_trail_json () = locked recent_ints_json

(* ---------- the resume mark ----------

   A file beside the autosave that records one durable fact: the autosave holds
   the running machine's latest state. A worker that starts restores the
   autosave only when the mark is there ([resume_autosave]). It is a record,
   not a gate on Keepers: nothing a Keeper asks for is refused by it. Without
   it a restart cannot tell the autosave of a machine that was still running
   from one a machine left behind when it was ejected, exited or faulted, and
   would bring that machine back; an exited program's stale mounted file would
   then overwrite a newer game save in its saves directory, a loss
   uninterrupted play never has.

   A machine writes the mark after a successful autosave, once until it next
   removes it. It is removed whenever the autosave stops holding what the
   machine is: a load or a restore of another slot installs a different
   machine, the program exits, an autosave fails, a run ends without one (a
   guest fault, a ledger that will not take a line, an exception), or the
   machine is ejected. The name has no checkpoint extension, so no listing of
   the directory shows it as a slot. *)
let resume_mark_path ~dir = Filename.concat dir "autosave.current"

let write_resume_mark st =
  if st.resume_marked then Ok ()
  else
    match
      Fs_compat.save_file_atomic (resume_mark_path ~dir:st.checkpoint_dir)
        "the autosave holds the running machine's latest state\n"
    with
    | Ok () ->
      st.resume_marked <- true;
      Ok ()
    | Error message -> Error message
;;

(* No file, or no directory for it to be in: either way there is no mark. *)
let remove_resume_mark ~dir =
  match Unix.unlink (resume_mark_path ~dir) with
  | () -> Ok ()
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, path) -> Error (path ^ ": " ^ Unix.error_message error)
;;

(* A load, or a restore of another slot, removes the mark before it installs
   its machine. The machine running now has no mark on disk from here: if the
   install then fails, that machine keeps running and its next autosave
   writes the mark again. *)
let remove_resume_mark_for_install ~dir =
  match remove_resume_mark ~dir with
  | Error message -> Error message
  | Ok () ->
    Option.iter (fun running -> running.resume_marked <- false) !state;
    Ok ()
;;

(* [st]'s autosave no longer holds what [st] is. *)
let forget_resume_mark st =
  st.resume_marked <- false;
  remove_resume_mark ~dir:st.checkpoint_dir
;;

let mark_not_removed message =
  "the mark that lets a restart resume the autosave could not be removed, so a restart \
   would bring that autosave back: "
  ^ message
;;

(* A load, a restore of another slot, or an eject removes the mark before it
   changes the machine. If the mark stays, a restart would bring back the
   machine that call replaced, so the call is refused and nothing changes. *)
let refused_for_mark ~nothing_was message =
  Unreadable
    (Printf.sprintf
       "the mark that lets a restart resume the autosave could not be removed, so nothing \
        was %s (a restart would bring back the machine running now): %s"
       nothing_was message)
;;

(* [reason] with what removing the mark did, so a removal that fails is
   reported beside what made it necessary and never dropped. *)
let reason_and_forget st reason =
  match forget_resume_mark st with
  | Ok () -> reason
  | Error message -> reason ^ "; " ^ mark_not_removed message
;;

let with_machine f =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st -> f st)
;;

(* The controller is the hotseat's pad. A hotseat game such as 삼국지3 asks
   each human ruler in turn at the same keyboard; on one shared machine a
   second Keeper's keys land in whoever's turn is on screen. The MSX lane had
   no such hand-off, and Keepers there swapped the program and restored slots
   under each other mid-campaign.

   Whoever moves the machine first holds it; everyone else is refused before
   anything happens and can still watch. The holder hands it on with [pass].
   A refused call takes nothing. *)
(* A call that runs the guest can fail two ways that are not the caller's
   arguments: the core meets an instruction it does not implement (ocaml-dos
   raises rather than misbehave quietly), or the ledger file will not take a
   line. Both come back as errors, not exceptions out of the tool. *)
(* A run's samples join [st.sound] before the count moves, so the clip sealed
   at the new count holds them. A run that raises leaves its samples in the
   core, and the next run's take carries them. *)
let running st f =
  publish_running ();
  let result =
    match f () with
    | result -> result
    | exception Cpu86.Unsupported message -> Error (Guest_fault message)
    | exception Sys_error message -> Error (Unreadable message)
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      mark_change ();
      Printexc.raise_with_backtrace exn backtrace
  in
  record_sound st;
  (match result with
   | Ok _ | Error (Unreadable _ | Guest_fault _) -> mark_change ()
   | Error
       ( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
       | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) ->
     publish_stable ());
  result
;;

let refuse_other st ~who =
  match Pad.held_by_another st.controller who with
  | Some holder -> Error (Held_by holder)
  | None -> Ok ()
;;

(* Who holds a machine that [who] loads or restores in place of this one. *)
let pad_after_install ~who =
  Pad.after_call (Option.bind !state (fun (st : machine) -> st.controller)) who Play Ran
;;

let with_control ~who f =
  let* () = require_activity () in
  with_machine (fun st ->
    match refuse_other st ~who with
    | Error e -> Error e
    | Ok () ->
      (* Taken before the call so the observation it returns names the new
         holder, and given back if the call is refused. *)
      let before = st.controller in
      let pad_if ending = Pad.after_call before who Play ending in
      st.controller <- pad_if Ran;
      let result =
        match running st (fun () -> f st) with
        | result -> result
        | exception exn ->
          (* Not one of the outcomes [running] types, so nothing says the call
             ran. The caller is about to be told it failed, and must not be
             left holding the pad for a call it was told did nothing. The
             guest may have moved without an autosave, so the mark goes; a
             removal that fails goes on the activity feed, since the
             exception is the answer. *)
          let backtrace = Printexc.get_raw_backtrace () in
          st.controller <- pad_if Nothing_happened;
          (match forget_resume_mark st with
           | Ok () -> ()
           | Error message -> note_activity ~who (mark_not_removed message));
          Printexc.raise_with_backtrace exn backtrace
      in
      match result with
      | Ok _ -> result
      (* The call ran and ended without an autosave: the machine may have
         moved past it, so the autosave no longer holds what it is. *)
      | Error (Unreadable message) -> Error (Unreadable (reason_and_forget st message))
      | Error (Guest_fault message) -> Error (Guest_fault (reason_and_forget st message))
      | Error
          ( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
          | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) ->
        st.controller <- pad_if Nothing_happened;
        result)
;;

(* ---------- observation ---------- *)

(* Graphics modes leave [screen_text] at whatever the text page last held, so
   a VGA game is invisible to the caller. Two summaries close that gap. Both
   read the frame the same way real hardware would: a pixel the raster has
   not written yet reads as black, never as an exception. *)
let luminance r g b = (r * 30 + g * 59 + b * 11) / 100

let frame_summaries m =
  let width, height = Dos_machine.frame_dims m in
  let rgb = Dos_machine.frame_rgb m in
  let byte i = if i < String.length rgb then Char.code rgb.[i] else 0 in
  let nonblack = ref 0 in
  let cols = max 1 (width / 8) and rows = max 1 (height / 16) in
  let ramp = " .:-=+*#%@" in
  let b = Buffer.create ((cols + 1) * rows) in
  for r = 0 to rows - 1 do
    for c = 0 to cols - 1 do
      let sum = ref 0 in
      let lit = ref false in
      for y = r * 16 to min (r * 16 + 15) (height - 1) do
        for x = c * 8 to min (c * 8 + 7) (width - 1) do
          let i = (y * width + x) * 3 in
          let r' = byte i and g' = byte (i + 1) and b' = byte (i + 2) in
          if r' > 8 || g' > 8 || b' > 8 then lit := true;
          sum := !sum + luminance r' g' b'
        done
      done;
      if !lit then incr nonblack;
      let avg = !sum / (8 * 16) in
      Buffer.add_char b ramp.[min 9 (avg * 10 / 256)]
    done;
    Buffer.add_char b '\n'
  done;
  (cols, rows, !nonblack, Buffer.contents b)
;;

(* The name the program's saves are kept under: masc_dos_load keeps them in
   a directory named after the inventory entry. *)
let saves_name_of st = Filename.basename st.saves_dir

let observe st =
  let m = st.m in
  let cpu = Dos_machine.cpu_of m in
  let width, height = Dos_machine.frame_dims m in
  let _cols, _rows, nonblack, ascii = frame_summaries m in
  {
    steps = st.steps;
    video_mode = Dos_machine.video_mode m;
    width;
    height;
    cs = Cpu86.seg cpu 1;
    psp = Dos_machine.psp_seg_of m;
    ip = Cpu86.dump_ip cpu;
    exited = Dos_machine.exited m;
    exit_code = Dos_machine.exit_code m;
    halted = Dos_machine.halted m;
    waiting_for_key = Dos_machine.kbd_waiting m;
    ticks = Dos_machine.tick_count m;
    screen_text = Dos_machine.screen_text_utf8 m;
    frame_nonblack = nonblack;
    frame_ascii = ascii;
    program = Some st.program;
    saves_name = Some (saves_name_of st);
    controller = st.controller;
    files = Dos_machine.mounted_names m;
  }
;;

(* ---------- ledger ---------- *)

let entry_json e : Yojson.Safe.t =
  `Assoc
    [ ("step", `Int e.at_step); ("who", `String e.who); ("key", `String e.key_name) ]
;;

(* The file first, then the list. A failed append -- a full disk, a mode
   changed under the process -- raises out of here before the key reaches the
   ring, so recording it first would leave a key in [ledger ()] that the guest
   never got and no file remembers. *)
let append_entry st e =
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_wronly ]
    0o644
    st.ledger_path
    (fun oc ->
      output_string oc (Yojson.Safe.to_string (entry_json e));
      output_char oc '\n');
  st.entries <- e :: st.entries
;;

(* ---------- time ---------- *)

let clamp_steps steps =
  if steps < 1 || steps > max_steps_per_call then
    Error
      (Invalid_request
         (Printf.sprintf "steps must be 1..%d, got %d" max_steps_per_call steps))
  else Ok steps
;;

(* [run_until] calls [stop] once per completed machine step, including idle
   wait clocks. Preserve that execution clock for the input ledger and its
   deterministic timing. The report separately counts guest instructions.
   Keep the clock aligned after a fault, before returning its original trace. *)
let run_counted st ~max_steps =
  let completed = ref 0 in
  match
    Dos_machine.run_until st.m ~max_steps ~stop:(fun _ ->
      incr completed;
      false)
  with
  | report ->
    st.steps <- st.steps + report.Dos_machine.machine_steps;
    report
  | exception fault ->
    let backtrace = Printexc.get_raw_backtrace () in
    st.steps <- st.steps + !completed;
    Printexc.raise_with_backtrace fault backtrace
;;

(* Runs the budget straight through, with nothing watching. *)
let advance_blind st ~budget =
  let before = Dos_machine.input_requests st.m in
  let report = run_counted st ~max_steps:budget in
  { steps_run = report.Dos_machine.machine_steps
  ; instructions_run = report.Dos_machine.instructions
  ; elapsed_cycles = report.Dos_machine.elapsed_cycles
  ; settled = false
  ; input_requests = Dos_machine.input_requests st.m - before
  ; keys_pressed = 0
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

(* When a run stops. The two watched ways read the machine once per
   [settle_chunk] and count a reading only when the guest found the keyboard
   ring empty since the one before. Neither proves that a game reached its next
   prompt: a transition that polls the keyboard over a still screen for longer
   than the rule waits looks the same. Callers can instead run an explicit
   machine-step allowance with [until_ready=false]. *)
type stop =
  | Budget_spent
  | Next_key
      (* The screen memory is the same as it was one reading ago. The poll
         alone can stop mid-repaint: a program in its own loop takes a key and
         asks for the next one 631 instructions later (measured on ZZT) while
         the repaint it started is still half-written. *)
  | At_rest
      (* [rest_readings] such readings since the last one that showed a screen
         this run had not shown before. A blinking prompt goes back and forth
         between screens already shown, so it is at rest too. A reading
         without a poll and without a new screen neither counts nor starts
         over: a program that halts between timer ticks polls once in about
         131,000 steps, and comes to rest after about 3,100,000. *)

(* Runs until [stops] answers true to a reading, or the budget is spent. *)
let advance_watching st ~budget ~stops =
  let m = st.m in
  let requests_before = Dos_machine.input_requests m in
  let ran = ref 0 and instructions = ref 0 and cycles = ref 0 in
  let settled = ref false in
  while (not !settled) && !ran < budget && not (Dos_machine.exited m) do
    let asked_before = Dos_machine.input_requests m in
    let report = run_counted st ~max_steps:(min settle_chunk (budget - !ran)) in
    ran := !ran + report.Dos_machine.machine_steps;
    instructions := !instructions + report.Dos_machine.instructions;
    cycles := !cycles + report.Dos_machine.elapsed_cycles;
    let asked = Dos_machine.input_requests m > asked_before in
    let complete = report.Dos_machine.machine_steps = settle_chunk in
    settled := stops ~asked ~complete ~screen:(Dos_machine.screen_digest m)
  done;
  { steps_run = !ran
  ; instructions_run = !instructions
  ; elapsed_cycles = !cycles
  ; settled = !settled
  ; input_requests = Dos_machine.input_requests m - requests_before
  ; keys_pressed = 0
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

let advance st ~budget ~stop =
  match stop with
  | Budget_spent -> advance_blind st ~budget
  | Next_key ->
    let previous = ref (Dos_machine.screen_digest st.m) in
    advance_watching st ~budget ~stops:(fun ~asked ~complete:_ ~screen ->
      let same = screen = !previous in
      previous := screen;
      asked && same)
  | At_rest ->
    let shown = ref [ Dos_machine.screen_digest st.m ] in
    let quiet = ref 0 in
    advance_watching st ~budget ~stops:(fun ~asked ~complete ~screen ->
      if not (List.mem screen !shown) then begin
        shown := screen :: !shown;
        quiet := 0
      end
      (* A short tail spends the remaining budget without earning a
         full reading toward rest. *)
      else if complete && asked then incr quiet;
      !quiet >= rest_readings)
;;

(* ---------- the program's own saves ---------- *)

(* A DOS game saves by writing a file, and Dos_machine keeps what the guest
   wrote only in its mount table. Without this a server restart, an eject or
   the next load took every campaign with it: the MSX 삼국지2 lane lost its
   Keepers' games that way. After every call that ran the guest, a file whose
   mounted contents differ from what is on disk is written to [saves_dir],
   and the next load of the same program mounts it over the inventory copy.

   A file the program deletes is not carried: the inventory copy comes back
   at the next load. None of the games this lane runs delete their saves. *)

(* A name a file may be kept under: one plain name, never a path or a drive.
   The inventory's names pass the same test, and so does every name a guest
   creates before it reaches [saves_dir] -- DOS accepts "/" as a separator,
   and a guest asked for a save name will take "../../X". *)
let escapes name =
  String.contains name '/'
  || String.contains name '\\'
  || String.contains name ':'
  || String.equal name ".."
  || String.starts_with ~prefix:"." name
;;

(* Writes every changed file and returns what did not reach disk, one line
   per file. A file is recorded as kept only once it is on disk, so a failed
   write is tried again after the next call. A name that is a path is never
   written; it is recorded as seen so it is reported once, not on every call. *)
let keep_writes st =
  List.filter_map
    (fun name ->
      match Dos_machine.read_mounted st.m name with
      | None -> None
      | Some now ->
        (match Hashtbl.find_opt st.kept name with
         | Some before when String.equal before now -> None
         | _ when escapes name ->
           Hashtbl.replace st.kept name now;
           Some (name ^ ": a path, not a file name; it stays in this machine only")
         | _ ->
           (match
              Fs_compat.mkdir_p st.saves_dir;
              Fs_compat.save_file_atomic (Filename.concat st.saves_dir name) now
            with
            | Ok () ->
              Hashtbl.replace st.kept name now;
              None
            | Error message -> Some (name ^ ": " ^ message)
            | exception Sys_error message -> Some (name ^ ": " ^ message)
            | exception Unix.Unix_error (error, operation, path) ->
              Some (name ^ ": " ^ operation ^ " " ^ path ^ ": " ^ Unix.error_message error)
            | exception (Eio.Io _ as exn) ->
              Some (name ^ ": " ^ Printexc.to_string exn))))
    (Dos_machine.mounted_names st.m)
;;

(* The lane's part of a checkpoint: what the machine bytes do not carry. The
   machine bytes are Dos_snapshot's and carry their own format; this number
   covers the meta beside them. Bump it by hand when [checkpoint_meta] changes
   shape or meaning -- a checkpoint of any other number is refused, and
   nothing reads an old one. *)
let checkpoint_format = 1

(* The one slot autosave writes to. A literal that never fails
   [Machine_checkpoint.slot_of_string] -- "autosave" is 8 lowercase letters --
   parsed once here so every caller shares the same validated value instead
   of a string repeated at each call site. *)
let autosave_slot =
  match Machine_checkpoint.slot_of_string "autosave" with
  | Ok s -> s
  | Error message -> failwith message
;;

(* Where a new incarnation's first autosave copies whatever [autosave_slot]
   already held, before writing its own state there. That prior file is
   another history's last autosave, and a fresh load's or a named restore's
   first write must not erase it silently. *)
let autosave_prev_slot =
  match Machine_checkpoint.slot_of_string "autosave-prev" with
  | Ok s -> s
  | Error message -> failwith message
;;

(* A slot name is either one the lane writes itself or one a caller chose. A
   manual save may only take the second kind: [masc_dos_save slot=autosave]
   used to replace the file every load and restore offers back, with no
   confirmation. Names are compared without case because a case-folding
   filesystem maps "AUTOSAVE" onto autosave.ckpt. *)
type named_slot = Machine_checkpoint.slot

type slot =
  | Named of named_slot
  | Current_autosave
  | Previous_autosave

let classify_slot slot =
  let name = String.lowercase_ascii (Machine_checkpoint.slot_to_string slot) in
  if String.equal name (Machine_checkpoint.slot_to_string autosave_slot) then Current_autosave
  else if String.equal name (Machine_checkpoint.slot_to_string autosave_prev_slot) then
    Previous_autosave
  else Named slot
;;

(* The file a classified slot names. A lane-owned slot names its canonical
   file however the caller spelled it: on a case-sensitive filesystem
   "AUTOSAVE.ckpt" is another file, and on a case-folding one a write counter
   keyed by that spelling would miss the lane's own writes to autosave.ckpt. *)
let checkpoint_slot = function
  | Named named -> named
  | Current_autosave -> autosave_slot
  | Previous_autosave -> autosave_prev_slot
;;

let checkpoint_meta st ~who : Yojson.Safe.t =
  `Assoc
    [ ("program", `String st.program)
    ; ("saves", `String (Filename.basename st.saves_dir))
    ; ("steps", `Int st.steps)
    ; ("saved_by", `String who)
    ; ("ledger", `List (List.rev_map entry_json st.entries))
    ]
;;

(* How many times this lane replaced each checkpoint file, keyed by its path,
   written only while holding [lock]. A restore reads its slot outside the
   lock; it records this count first and commit refuses when a lane save
   replaced the slot in between, so the restored machine is never older than
   the checkpoint the slot now holds. A path this lane never wrote counts 0. *)
let checkpoint_writes : (string, int) Hashtbl.t = Hashtbl.create 8

let checkpoint_write_count path =
  Option.value ~default:0 (Hashtbl.find_opt checkpoint_writes path)

let mark_checkpoint_write path =
  Hashtbl.replace checkpoint_writes path (checkpoint_write_count path + 1)

(* Writes the machine to [slot] under the lock the caller already holds. [save]
   and the autosave at the end of every run both go through here, so the two
   cannot disagree on what a checkpoint holds. *)
let write_checkpoint st ~who ~dir ~slot =
  let header =
    { Machine_checkpoint.machine = Machine_checkpoint.Dos
    ; format = checkpoint_format
    ; core = Dos_core_identity.source_digest
    }
  in
  match Dos_snapshot.save st.m with
  | Error e -> Error (Unsaveable (Dos_snapshot.save_error_to_string e))
  | Ok machine_bytes ->
    (match
       Machine_checkpoint.write ~dir slot header ~meta:(checkpoint_meta st ~who)
         ~machine_bytes
     with
     | Ok () ->
       mark_checkpoint_write (Machine_checkpoint.path ~dir slot);
       Ok ()
     | Error message -> Error (Unreadable message))
;;

(* Copies what [autosave_slot] holds to [autosave_prev_slot], so the file an
   incarnation's first autosave replaces survives it. A copy and not a rename:
   the autosave stays in place until the new one replaces it atomically, so a
   copy that fails, or a write that fails after it, leaves the autosave as it
   was. Nothing here is swallowed. No file at [autosave_slot] means there is
   nothing to keep. The copy is made from the lane's own file and not read as
   a checkpoint, so one this server cannot decode is kept like any other. *)
let keep_previous_autosave ~dir =
  if not (Sys.file_exists (Machine_checkpoint.path ~dir autosave_slot)) then Ok ()
  else
    match
      Machine_checkpoint.copy ~dir ~from:autosave_slot ~to_:autosave_prev_slot
    with
    | Ok () ->
      mark_checkpoint_write (Machine_checkpoint.path ~dir autosave_prev_slot);
      Ok ()
    | Error message -> Error message
;;

(* The autosave at the end of a call that ran the guest to an answer. It runs
   under the machine's lock inside [ran_then_kept], so the state it writes is
   the one the call's observation reports and no other Keeper's call lands
   between the two.

   A fault, a refusal and an unreadable ledger never get here: the machine
   left by a fault faults again on its next step, and writing it would replace
   the last resume point that works. A program that has exited has nothing to
   resume. A failed write is reported in [ran.autosave] and never turns the
   call into an error, because the guest moved either way.

   Until [previous_kept], the first autosave keeps whatever [autosave_slot]
   held, by copying it to [autosave_prev_slot] first: that file is another
   history's last save, and a load's or a named restore's very next call must
   not silently overwrite it. If the copy fails nothing is written and the
   reason is reported, so the old autosave stays and the next call tries
   again. Every autosave after that is this history replacing its own last
   save. A success writes the resume mark; an exit or a failure removes it. *)
let autosave_after st ~who =
  if Dos_machine.exited st.m then
    (* Nothing to resume: the autosave is the program before it exited. *)
    (match forget_resume_mark st with
     | Ok () -> Not_attempted
     | Error message -> Autosave_failed ("the program has exited, and " ^ mark_not_removed message))
  else begin
    let kept =
      if st.previous_kept then Ok () else keep_previous_autosave ~dir:st.checkpoint_dir
    in
    match kept with
    | Error message ->
      Autosave_failed
        (reason_and_forget st
           (Printf.sprintf "the previous autosave could not be kept, so nothing was written: %s"
              message))
    | Ok () ->
      st.previous_kept <- true;
      (match write_checkpoint st ~who ~dir:st.checkpoint_dir ~slot:autosave_slot with
       | Error e -> Autosave_failed (reason_and_forget st (error_to_string e))
       | Ok () ->
         (match write_resume_mark st with
          | Ok () -> Autosaved
          | Error message ->
            Autosave_failed
              ("the autosave was written, but the mark that lets a restart resume it was \
                not, so a restart would start with no machine: " ^ message)))
  end
;;

type restored_meta = {
  saved_program : string;
  saved_saves : string;
  saved_steps : int;
  saved_by : string;
  saved_ledger : entry list;  (* oldest first *)
}

(* Every field the lane wrote, or the checkpoint is corrupt: a missing step
   count is not zero and a missing ledger is not empty. *)
let meta_of_json json =
  let corrupt message = Error (Checkpoint_refused (Machine_checkpoint.Corrupt message)) in
  let field name =
    match json with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  let entry_of = function
    | `Assoc fields ->
      (match
         ( List.assoc_opt "step" fields
         , List.assoc_opt "who" fields
         , List.assoc_opt "key" fields )
       with
       | Some (`Int at_step), Some (`String who), Some (`String key_name) ->
         Some { at_step; who; key_name }
       | _ -> None)
    | _ -> None
  in
  match field "program", field "saves", field "steps", field "ledger", field "saved_by" with
  | ( Some (`String program)
    , Some (`String saves)
    , Some (`Int steps)
    , Some (`List items)
    , Some (`String saved_by) ) ->
    let ledger = List.filter_map entry_of items in
    let rec ordered previous = function
      | [] -> true
      | e :: rest -> e.at_step >= previous && e.at_step <= steps && ordered e.at_step rest
    in
    if List.length ledger <> List.length items then corrupt "a ledger line does not read"
    else if not (ordered 0 ledger) then corrupt "the ledger does not fit the saved step count"
    else if escapes saves || String.equal saves "" then corrupt "the saves name is a path"
    else Ok { saved_program = program; saved_saves = saves; saved_steps = steps; saved_by; saved_ledger = ledger }
  | _ -> corrupt "the lane's fields are missing"
;;

let snapshot_error_to_checkpoint_error = function
  | Dos_snapshot.Wrong_format { saved; supported } ->
    Machine_checkpoint.Other_format { saved; expected = supported }
  | (Dos_snapshot.Not_a_snapshot | Dos_snapshot.Corrupt _) as e ->
    Machine_checkpoint.Corrupt (Dos_snapshot.error_to_string e)
;;

let check_snapshot_header machine_bytes =
  match Dos_snapshot.header machine_bytes with
  | Error e -> Error (snapshot_error_to_checkpoint_error e)
  | Ok { Dos_snapshot.format; core = _ } ->
    if format <> Dos_snapshot.format_version then
      Error
        (Machine_checkpoint.Other_format
           { saved = format; expected = Dos_snapshot.format_version })
    else Ok ()
;;

(* Read only, through {!Machine_checkpoint}'s header, meta and {!Dos_snapshot.header}
   -- never {!Dos_snapshot.restore}, which would reconstruct the whole guest
   machine just to say who last saved it. The snapshot header and [meta_of_json]
   use the same format and metadata schema checks as restore. This lookup does
   not validate payload checksums, decoding, or guest consistency. A file that
   is there but will not read
   is its own answer: reporting it as "nothing there" would hide it until the
   next run replaced it. *)
let lookup_slot ~dir slot =
  match
    Machine_checkpoint.read ~dir slot ~machine:Machine_checkpoint.Dos
      ~format:checkpoint_format
  with
  | Error (Machine_checkpoint.No_slot _) -> No_autosave
  | Error
      ((Machine_checkpoint.Unreadable _
       | Machine_checkpoint.Other_machine _
       | Machine_checkpoint.Other_format _
       | Machine_checkpoint.Corrupt _) as e) ->
    Autosave_unreadable (Machine_checkpoint.error_to_string e)
  | Ok { Machine_checkpoint.meta; machine_bytes; header = _ } ->
    (match Unix.stat (Machine_checkpoint.path ~dir slot) with
     | exception Unix.Unix_error (e, _, _) ->
       Autosave_unreadable (Unix.error_message e)
     | st ->
       (match check_snapshot_header machine_bytes with
        | Error e -> Autosave_unreadable (Machine_checkpoint.error_to_string e)
        | Ok () ->
          (match meta_of_json meta with
           | Error e -> Autosave_unreadable (error_to_string e)
           | Ok m ->
             Autosave
               { program = m.saved_program
               ; steps = m.saved_steps
               ; saved_by = m.saved_by
               ; mtime = st.Unix.st_mtime
               })))
;;

let lookup_autosave ~dir = lookup_slot ~dir autosave_slot
;;

let lookup_previous_autosave ~dir = lookup_slot ~dir autosave_prev_slot
;;

(* Every call that ran the guest ends here. The guest has moved whatever the
   disk did, so the observation always comes back; a save that did not reach
   disk rides along in [unsaved] instead of turning the call into an error a
   caller would answer by sending the same keys again. The autosave is written
   after the game's own saves, and the record is built from named results so
   the order is not left to the compiler. *)
let ran_then_kept st ~who ran =
  let unsaved = keep_writes st in
  let autosave = autosave_after st ~who in
  Ok (observe st, { ran with unsaved; autosave })
;;

(* The saves over inventory, matched the way DOS matches names. Preparation
   snapshots the lane counter first; commit rejects a concurrent guest run. *)
let with_saves ~saves_dir files =
  match
    if Fs_compat.is_directory saves_dir then
      Sys.readdir saves_dir
      |> Array.to_list
      |> List.filter (fun f -> not (escapes f))
      |> List.filter (fun f -> not (Sys.is_directory (Filename.concat saves_dir f)))
      |> List.map (fun f ->
        (f, In_channel.with_open_bin (Filename.concat saves_dir f) In_channel.input_all))
    else []
  with
  | exception Sys_error message -> Error (Unreadable message)
  | saved ->
    let folded (name, _) = String.uppercase_ascii name in
    let inventory_only =
      List.filter (fun f -> not (List.exists (fun s -> folded s = folded f) saved)) files
    in
    Ok (inventory_only @ saved)
;;

(* ---------- lifecycle ---------- *)

(* DOS folds filenames to upper case, so DATA.DAT and data.dat are one name to
   the guest: mounting both leaves one shadowing the other while the
   observation still lists two, and the program reads bytes the inventory does
   not appear to hold. A host that keeps them apart is not a reason to guess
   which one the program meant. *)
let dos_name_collision files =
  let rec go seen = function
    | [] -> None
    | (name, _) :: rest ->
      let folded = String.uppercase_ascii name in
      (match List.assoc_opt folded seen with
       | Some earlier -> Some (earlier, name)
       | None -> go ((folded, name) :: seen) rest)
  in
  go [] files
;;

(* DOS takes both "MZ" and "ZM" as an EXE signature, and so does the core's
   loader. The signature only chooses which loader gets the image; the core
   decides whether it can place it. *)
let has_exe_signature image =
  String.length image >= 2
  && ((Char.equal image.[0] 'M' && Char.equal image.[1] 'Z')
      || (Char.equal image.[0] 'Z' && Char.equal image.[1] 'M'))
;;

(* ---------- program images ---------- *)

(* The core's EXE loader raises [Invalid_argument] on an image it cannot
   place: a header shorter than its fixed part, a module that ends inside its
   header, a file a page or more short of its module, a relocation table past
   the file. An exception out of [prepare_load] reaches the caller as a crash,
   not as the caller's mistake. [image_of_bytes] asks the core first
   ([Dos_machine.exe_payload_bytes]) and returns the image as a value only
   when the loader can take it. The header rules live in the core alone.

   Two refusals are stricter than the loader, on purpose:

   - A COM image of more than [max_com_bytes]. [load_com] copies any size up
     to the end of memory, but it then writes the 2-byte return word at
     PSP:FFFE, which lies inside such an image, and points SP there. The
     program is placed with its tail overwritten and its stack on top of it.
     DOS itself refuses a COM that does not fit its segment.
   - An EXE module of more than [max_exe_payload_bytes]. [load_exe] places it
     without complaint: addresses run modulo 1MB, so the bytes past the end of
     memory land on address 0 and overwrite the interrupt vector table.

   test_dos_lane_image runs the real loader beside the check and shows both
   facts with the loader itself, so a pin bump that moves either turns it
   red. *)

(* The machine's address space: 20 address lines. *)
let memory_bytes = 0x100000
let last_address = memory_bytes - 1

(* Both loaders put the image no lower than segment 0x1000 plus the 256-byte
   PSP. *)
let image_floor = 0x10100

(* The image starts at PSP:0100 and the return word sits at PSP:FFFE, so the
   largest image that leaves the word outside it ends at offset 0xFEFE: 65,278
   bytes. *)
let max_com_bytes = 0xFFFE - 0x100

let max_exe_payload_bytes = memory_bytes - image_floor

type image =
  | Com of string
  | Exe of string

let image_of_bytes ~program_name image =
  let refuse fmt = Printf.ksprintf (fun message -> Error (Invalid_request message)) fmt in
  let size = String.length image in
  if size = 0 then refuse "%s is empty" program_name
  else if not (has_exe_signature image) then
    if size > max_com_bytes then
      refuse "%s is %d bytes, more than a COM image holds (%d)" program_name size max_com_bytes
    else Ok (Com image)
  else
    match Dos_machine.exe_payload_bytes image with
    | Error reason -> refuse "%s is an MZ executable the core cannot load: %s" program_name reason
    | Ok payload when payload > max_exe_payload_bytes ->
      refuse "%s holds %d bytes of program, more than fit in memory (%d)" program_name payload
        max_exe_payload_bytes
    | Ok _ -> Ok (Exe image)
;;

let load_image machine = function
  | Com image -> Dos_machine.load_com machine image
  | Exe image -> Dos_machine.load_exe machine image
;;

type prepared_load = {
  load_machine : (Dos_machine.t * (string, string) Hashtbl.t * recorder) option ref;
  load_program : string;
  load_ledger_dir : string;
  load_saves_dir : string;
  load_checkpoint_dir : string;
  load_change_count : int;
}

let held_of = function
  | No_autosave -> None
  | Autosave status -> Some (Held status)
  | Autosave_unreadable reason -> Some (Held_unreadable reason)
;;

(* What a machine started now would discard, if anything. Its first autosave
   copies the autosave to [autosave_prev_slot] and replaces that slot, so the
   previous autosave is lost exactly when both files exist; with no autosave
   there is nothing to copy and the previous one stays, and with no previous
   one the autosave moves into the slot and survives. An unreadable file counts
   as there: the campaign it held may be the only copy. The files are read only
   to name them in a refusal, after both are known to exist. *)
let discard_at_stake ~dir =
  let exists slot = Sys.file_exists (Machine_checkpoint.path ~dir slot) in
  if not (exists autosave_slot && exists autosave_prev_slot) then None
  else
    match held_of (lookup_previous_autosave ~dir), held_of (lookup_autosave ~dir) with
    | Some previous, Some current -> Some { previous; current }
    | None, _ | _, None -> None (* a file vanished between the check and the read *)
;;

let check_previous_autosave_consent ~dir = function
  | Discard_previous_autosave -> Ok ()
  | Keep_previous_autosave ->
    (match discard_at_stake ~dir with
     | None -> Ok ()
     | Some discard -> Error (Would_discard_previous_autosave discard))
;;

(* Puts the program's files in the machine, one by one. The core reads each
   name the way DOS does: upper-cased and cut to 8.3, a directory made for
   every [\\] or [/]. Two names can reach one file that way ("LONGFILENAME.TXT"
   and "LONGFILE.TXT"), and the second would replace the first without a word.
   [read_mounted] reads a name through the same rule as [mount_file], so a name
   that is already there is refused. *)
let mount_files machine files =
  List.fold_left
    (fun mounted (name, contents) ->
      let* () = mounted in
      match Dos_machine.read_mounted machine name with
      | Some _ ->
          Error (Invalid_request (Printf.sprintf
            "%s is the same file to DOS as an earlier one; the guest can only see one" name))
      | None ->
          (match Dos_machine.mount_file machine name contents with
           | Ok () -> Ok ()
           | Error reason ->
               Error (Invalid_request (Printf.sprintf "%s cannot be a file on the DOS drive: %s" name reason))))
    (Ok ()) files
;;

(* What the machine holds under the names it reports. [keep_writes] compares a
   file against this by the name [Dos_machine.mounted_names] gives, which is
   the name after DOS has read it, so the table is built from the machine and
   not from the names the caller passed. *)
let kept_of_mounted machine =
  let kept = Hashtbl.create 16 in
  List.iter
    (fun name -> Option.iter (Hashtbl.replace kept name) (Dos_machine.read_mounted machine name))
    (Dos_machine.mounted_names machine);
  kept
;;

let prepare_load ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave ~program_name ~program_bytes ~files =
  let* () = require_activity () in
  (* Guest writes raise this counter. A load must not install a save overlay
     read across a concurrent run of the old machine. *)
  let load_change_count = locked (fun () -> !change_count) in
  let* image = image_of_bytes ~program_name program_bytes in
  let* files = with_saves ~saves_dir files in
  match dos_name_collision files with
  | Some (earlier, later) ->
      Error (Invalid_request (Printf.sprintf
        "%s and %s are one name to DOS; the guest can only see one" earlier later))
  | None ->
      let* () = check_previous_autosave_consent ~dir:checkpoint_dir previous_autosave in
      let m = Dos_machine.create () in
      let sound = attach_observers m in
      let* () = mount_files m files in
      load_image m image;
      let kept = kept_of_mounted m in
      Ok {load_machine=ref (Some (m, kept, sound)); load_program=program_name;
          load_ledger_dir=ledger_dir; load_saves_dir=saves_dir;
          load_checkpoint_dir=checkpoint_dir; load_change_count}
;;

let commit_load ~who prepared ~announce =
  locked (fun () ->
    let* () = require_activity () in
    let* () = match !state with None -> Ok () | Some st -> refuse_other st ~who in
    if !change_count <> prepared.load_change_count then
      Error (Invalid_request "DOS machine changed during load preparation; request the load again")
    else match !(prepared.load_machine) with
    | None -> Error (Invalid_request "DOS load preparation was already consumed")
    | Some (m, kept, sound) ->
      match remove_resume_mark_for_install ~dir:prepared.load_checkpoint_dir with
      | Error message -> Error (refused_for_mark ~nothing_was:"loaded" message)
      | Ok () ->
      prepared.load_machine := None;
      let ledger_path = Filename.concat prepared.load_ledger_dir "ledger.jsonl" in
      match
        Fs_compat.mkdir_p prepared.load_ledger_dir;
        Out_channel.with_open_bin ledger_path (fun _ -> ())
      with
      | exception Sys_error message -> Error (Unreadable message)
      | exception Unix.Unix_error (error, operation, path) ->
        Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
      | exception (Eio.Io _ as exn) ->
        Error (Unreadable (Printexc.to_string exn))
      | () ->
        let st = {m; steps=0; program=prepared.load_program; ledger_path; entries=[];
          saves_dir=prepared.load_saves_dir; checkpoint_dir=prepared.load_checkpoint_dir; kept;
          controller=pad_after_install ~who; incarnation=Random_id.uuid_v7 (); previous_kept=false;
          resume_marked=false; sound} in
        state := Some st;
        mark_change ();
        note_activity ~who (Printf.sprintf "load %s" prepared.load_program);
        (* From here the machine is installed and the loader holds it, so
           whatever the boot does, the answer is [Ok] with how it ended and
           [announce] runs once: a result that said "nothing was loaded"
           would be false, and a skipped announce would hide a machine that
           changed. The core can raise out of a run (a malformed EXEC child);
           that is a boot fault too. Cancellation is not a fault. *)
        let booted =
          match
            running st (fun () ->
              let ran = advance st ~budget:boot_steps ~stop:Next_key in
              ran_then_kept st ~who ran)
          with
          | Ok settled -> Ok settled
          | Error (Guest_fault message) -> Error (Unimplemented_instruction message)
          | Error
              (( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _
               | Unreadable _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
               | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) as error) ->
            Error (Core_exception (error_to_string error))
          | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
          | exception exn -> Error (Core_exception (Printexc.to_string exn))
        in
        (match booted with
         | Error (Unimplemented_instruction _) ->
           note_activity ~who "boot faulted: unimplemented_instruction"
         | Error (Core_exception _) ->
           note_activity ~who "boot faulted: core_exception"
         | Ok _ -> ());
        announce ();
        (match booted with
         | Ok (observation, ran) -> Ok (observation, Booted ran)
         | Error fault -> Ok (observe st, Boot_faulted fault)))
;;

let load ~who ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave ~program_name ~program_bytes ~files ~announce =
  let* prepared = prepare_load ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave
      ~program_name ~program_bytes ~files in
  commit_load ~who prepared ~announce
;;

let eject ~who ~announce () =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st ->
      (match refuse_other st ~who with
       | Error e -> Error e
       | Ok () ->
         (* An ejected machine stays restorable from its autosave, but a
            restart does not bring it back. *)
         (match forget_resume_mark st with
          | Error message -> Error (refused_for_mark ~nothing_was:"ejected" message)
          | Ok () ->
            state := None;
            mark_change ();
            note_activity ~who "eject";
            announce ();
            Ok ())))
;;

let pass ~who ~to_ ~announce =
  let* () = match to_ with None -> Ok () | Some _ -> require_activity () in
  with_machine (fun st ->
    match refuse_other st ~who with
    | Error e -> Error e
    | Ok () ->
      let ask : Pad.ask = match to_ with Some name -> Hand_to name | None -> Free_the_pad in
      st.controller <- Pad.after_call st.controller who ask Ran;
      note_activity ~who
        (match to_ with Some name -> "pass -> " ^ name | None -> "release control");
      announce ();
      Ok (observe st))
;;

(* A holder that can no longer act cannot pass. The caller, which can read
   Keeper state (this module cannot), names the holder it found gone; the
   controller is freed only if that holder still has it, so a hand-off that
   landed in between is kept. *)
let release_left ~holder ~announce =
  with_machine (fun st ->
    if Pad.holds st.controller holder then begin
      st.controller <- None;
      note_activity ~who:holder "released (idle)";
      announce ();
      Ok true
    end
    else Ok false)
;;

let check_key_name name = Result.map (fun (_ : int) -> ()) (Dos_machine.key_of_string name)

let screen () = with_machine (fun st -> Ok (observe st))

type frame = { width : int; height : int; rgb : string }

let capture () =
  with_machine (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    Ok (observe st, { width; height; rgb = Dos_machine.frame_rgb st.m }))
;;

type identified_capture = {
  incarnation : string;
  observation : observation;
  frame : frame;
  input_count : int;
  input_ledger : entry list;
}

let capture_with_identity () =
  with_machine (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    Ok
      { incarnation = st.incarnation
      ; observation = observe st
      ; frame = { width; height; rgb = Dos_machine.frame_rgb st.m }
      ; input_count = List.length st.entries
      ; input_ledger = st.entries
      })
;;

type live =
  | Nothing_loaded
  | Unchanged of change_mark
  | Changed of change_mark * frame

(* Compare and copy under one lock hold, so the count, the incarnation and the
   pixels always describe the same machine state. An unchanged answer renders
   nothing. *)
let live ~since =
  locked (fun () ->
    match !state with
    | None -> Nothing_loaded
    | Some st ->
      let mark = { count = !change_count; incarnation = st.incarnation } in
      (match since with
       | Some seen when seen.count = mark.count
                        && String.equal seen.incarnation mark.incarnation -> Unchanged mark
       | Some _ | None ->
         let width, height = Dos_machine.frame_dims st.m in
         Changed (mark, { width; height; rgb = Dos_machine.frame_rgb st.m })))
;;

(* An observation: the mark, the pixels and the sound of the same machine
   state, under one lock hold. Reading seals the samples waiting since the
   last observation into the mark's clip. *)
let live_with_sound () =
  locked (fun () ->
    match !state with
    | None -> None
    | Some st ->
      let mark = { count = !change_count; incarnation = st.incarnation } in
      let width, height = Dos_machine.frame_dims st.m in
      Some (mark, { width; height; rgb = Dos_machine.frame_rgb st.m }, seal_sound st ~count:mark.count))
;;

let sound_samples clip = Machine_pcm.samples clip.pcm

let sound_wav clip =
  Machine_pcm.wav ~header:Dos_audio.wav_header ~rate:clip.rate clip.pcm
;;

let step ~who ~steps ~until_ready =
  with_control ~who (fun st ->
    match clamp_steps steps with
    | Error e -> Error e
    | Ok budget ->
      let ran = advance st ~budget ~stop:(if until_ready then At_rest else Budget_spent) in
      note_activity ~who (Printf.sprintf "step %d" ran.steps_run);
      ran_then_kept st ~who ran)
;;

(* ---------- input ---------- *)

let resolve_keys names =
  List.fold_left
    (fun acc name ->
      match acc with
      | Error _ -> acc
      | Ok resolved ->
        (match Dos_machine.key_of_string name with
         | Ok word -> Ok ((name, word) :: resolved)
         | Error message -> Error (Invalid_request message)))
    (Ok [])
    names
  |> Result.map List.rev
;;

(* A sequence spends one ceiling, not one per key. [budget] is what a single
   key may take -- a menu that repaints slowly needs room -- but the call as a
   whole stops at [max_steps_per_call], the same ceiling one masc_dos_step
   runs under. Per-key budgets multiply: sixty-four keys at four million each
   is a quarter of a billion machine steps held under the machine's mutex,
   with every other keeper queued behind it. A sequence that runs out comes
   back with [keys_pressed] below what was asked, and the caller sends the
   rest; the keys not pressed are not in the ledger and never reached the
   ring. *)
let press_resolved st ~who ~keys ~budget ~until_ready =
  let total = ref 0 and requests = ref 0 and pressed = ref 0 in
  let instructions = ref 0 and cycles = ref 0 in
  let last_settled = ref false in
  let last = List.length keys - 1 in
  List.iteri
    (fun i (name, word) ->
      let left = max_steps_per_call - !total in
      (* The default mode sends the next key once the guest asks for one over
         an unchanged screen. After the last key the caller reads the screen,
         so that run waits for rest; waiting for it between keys too would
         spend the call's ceiling on about five keys. Full-allowance mode
         deliberately sends one key: it does not infer permission to inject
         the remaining suffix from keyboard polling. *)
      let stop =
        if not until_ready then Budget_spent else if i < last then Next_key else At_rest
      in
      let ready = !pressed = 0 || (until_ready && !last_settled) in
      if left > 0 && ready then begin
        append_entry st { at_step = st.steps; who; key_name = name };
        Dos_machine.push_key st.m word;
        let ran = advance st ~budget:(min budget left) ~stop in
        total := !total + ran.steps_run;
        instructions := !instructions + ran.instructions_run;
        cycles := !cycles + ran.elapsed_cycles;
        requests := !requests + ran.input_requests;
        last_settled := ran.settled;
        incr pressed
      end)
    keys;
  { steps_run = !total
  ; instructions_run = !instructions
  ; elapsed_cycles = !cycles
  (* A key between others settles on less than rest: the call has only when
     its last key went in. *)
  ; settled = !last_settled && !pressed = last + 1
  ; input_requests = !requests
  ; keys_pressed = !pressed
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

let press_on st ~who ~keys ~steps ~until_ready =
  if keys = [] then Error (Invalid_request "keys must name at least one key")
  else if List.length keys > max_keys_per_call then
    Error
      (Invalid_request
         (Printf.sprintf "keys may name at most %d keys, got %d" max_keys_per_call
            (List.length keys)))
  else
    match clamp_steps steps with
    | Error e -> Error e
    | Ok budget ->
      (* Every name is resolved before anything is pressed: a typo must not
         leave half a sequence in the ring. *)
      (match resolve_keys keys with
       | Error e -> Error e
       | Ok resolved ->
         let ran = press_resolved st ~who ~keys:resolved ~budget ~until_ready in
         note_activity ~who ("press " ^ String.concat ","
           (List.map fst (List.take ran.keys_pressed resolved)));
         ran_then_kept st ~who ran)
;;

let press ~who ~keys ~steps ~until_ready =
  with_control ~who (fun st -> press_on st ~who ~keys ~steps ~until_ready)

let press_into ~saves_name ~who ~keys ~steps ~until_ready =
  with_control ~who (fun st ->
    let loaded = saves_name_of st in
    if String.equal loaded saves_name then press_on st ~who ~keys ~steps ~until_ready
    else Error (Other_program { expected = saves_name; loaded }))
;;

(* The mouse is state, not a queue. A key enters the ring and is gone; the
   cursor and buttons stay where they are put until someone moves them. That
   is why a click is one call doing two settings -- button down, then button
   up -- with the run split between them: a game that polls INT 33h or the
   BIOS data area reads the same press-and-release a human makes of it. The
   down half waits for ready like a key would, so a text-mode program that
   reacts and blocks costs no more than it needs; the up half always runs,
   whatever the down half saw, or the button would stay held for the next
   caller. A move ([buttons = 0]) sets the position and runs once. *)
(* The core's own mask for the mouse: bit 0 left, bit 1 right, bit 2 middle
   (Dos_machine.set_mouse). *)
let mouse_button_mask = 0b111

let click ~who ~x ~y ~buttons ~steps =
  with_control ~who (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    if x < 0 || y < 0 || x >= width || y >= height then
      Error
        (Invalid_request
           (Printf.sprintf "click must land inside the %dx%d frame, got (%d,%d)"
              width height x y))
    else if buttons land lnot mouse_button_mask <> 0 then
      Error
        (Invalid_request
           (Printf.sprintf
              "buttons is a bitmask of 1 left, 2 right and 4 middle (0 only moves), got %d"
              buttons))
    else
      match clamp_steps steps with
      | Error e -> Error e
      | Ok budget ->
        append_entry st
          { at_step = st.steps; who; key_name = Printf.sprintf "mouse(%d,%d,%d)" x y buttons };
        note_activity ~who (Printf.sprintf "click (%d,%d)" x y);
        Dos_machine.set_mouse st.m ~x ~y ~buttons;
        if buttons = 0 then begin
          let ran = advance st ~budget ~stop:At_rest in
          ran_then_kept st ~who ran
        end
        else begin
          let half = max 1 (budget / 2) in
          let down = advance st ~budget:half ~stop:Next_key in
          Dos_machine.set_mouse st.m ~x ~y ~buttons:0;
          let up = advance st ~budget:(budget - down.steps_run) ~stop:At_rest in
          ran_then_kept st ~who
            { steps_run = down.steps_run + up.steps_run
              ; instructions_run = down.instructions_run + up.instructions_run
              ; elapsed_cycles = down.elapsed_cycles + up.elapsed_cycles
              ; settled = up.settled
              ; input_requests = down.input_requests + up.input_requests
              ; keys_pressed = 0
              ; unsaved = []
              ; autosave = Not_attempted
              }
        end)
;;

let type_text ~who ~text ~steps ~until_ready =
  with_control ~who (fun st ->
    if String.length text = 0 then Error (Invalid_request "text must not be empty")
    else if String.length text > max_text_length then
      Error
        (Invalid_request
           (Printf.sprintf "text may be at most %d characters, got %d" max_text_length
              (String.length text)))
    else
      match clamp_steps steps with
      | Error e -> Error e
      | Ok budget ->
        let names = List.init (String.length text) (fun i -> String.make 1 text.[i]) in
        (match resolve_keys names with
         | Error e -> Error e
         | Ok resolved ->
           let ran = press_resolved st ~who ~keys:resolved ~budget ~until_ready in
           note_activity ~who (Printf.sprintf "type %d chars" ran.keys_pressed);
           ran_then_kept st ~who ran))
;;

(* ---------- checkpoints ---------- *)

let save ~who ~dir ~slot ~cap =
  with_machine (fun st ->
    (* Read under the lock, so what is reported replaced is what the write
       replaces and not what was there a moment before. *)
    let replaced =
      match lookup_slot ~dir slot with
      | No_autosave -> Fresh_slot
      | Autosave status -> Replaced status
      | Autosave_unreadable reason -> Replaced_unreadable reason
    in
    let room =
      match replaced with
      | Replaced _ | Replaced_unreadable _ -> Ok ()
      | Fresh_slot ->
        (match
           Machine_checkpoint.room cap ~dir ~suffix:Machine_checkpoint.extension
             ~counted:(fun slot ->
               match classify_slot slot with
               | Named _ -> true
               | Current_autosave | Previous_autosave -> false)
         with
         | Ok () -> Ok ()
         | Error no_room -> Error (No_room no_room))
    in
    let* () = room in
    match write_checkpoint st ~who ~dir ~slot with
    | Ok () ->
      note_activity ~who ("save " ^ Machine_checkpoint.slot_to_string slot);
      Ok (observe st, replaced)
    | Error e -> Error e)
;;

type deleted =
  | Deleted of autosave_status
  | Deleted_unreadable of string

let delete ~who ~dir ~slot =
  locked (fun () ->
    (* Read under the lock, so what is reported deleted is what the unlink
       removes. *)
    let held =
      match lookup_slot ~dir slot with
      | No_autosave -> None
      | Autosave status -> Some (Deleted status)
      | Autosave_unreadable reason -> Some (Deleted_unreadable reason)
    in
    match held with
    | None -> Error (Machine_checkpoint.Nothing_saved slot)
    | Some deleted ->
      let* () = Machine_checkpoint.remove ~dir ~suffix:Machine_checkpoint.extension slot in
      note_activity ~who ("delete " ^ Machine_checkpoint.slot_to_string slot);
      Ok deleted)
;;

type restore_payload = {
  restore_machine : Dos_machine.t;
  restore_sound : recorder;
  restore_kept : (string, string) Hashtbl.t;
  restore_meta : restored_meta;
  restore_entries : entry list;
  restore_staged_ledger : string;
  restore_ledger_path : string;
  restore_saves_dir : string;
  restore_checkpoint_dir : string;
  restore_slot : slot;
      (* Classified once by [prepare_restore]; its file is [checkpoint_slot]. *)
  restore_slot_writes : int;
  restore_previous_writes : int;
      (* How many times this lane replaced the previous autosave when the
         consent was checked. A load that lands between preparation and commit
         copies the autosave into that slot, and the restore's own first
         autosave would then discard what it just kept. *)
}

type prepared_restore = restore_payload option Atomic.t

let remove_restore_stage path =
  try Unix.unlink path with Unix.Unix_error (Unix.ENOENT,_,_) -> ()

let discard_prepared_restore prepared =
  match Atomic.exchange prepared None with
  | None -> ()
  | Some owned -> remove_restore_stage owned.restore_staged_ledger
;;

(* A restore of a named slot starts a new incarnation, as a load does: its
   first autosave copies the autosave to [autosave_prev_slot], so it discards
   the previous autosave and the same consent is asked. A restore of either
   lane-owned slot continues the history whose last save is that file, and
   loses nothing. The autosave's machine replaces only the autosave, which it
   holds, and leaves the previous autosave as it is
   ([previous_kept_on_restore]). The previous autosave's machine replaces only
   the previous autosave, which it holds, after keeping the autosave there. A
   slot that is not there is not asked about: the read reports it. *)
let check_restore_consent ~dir slot consent =
  match slot with
  | Current_autosave | Previous_autosave -> Ok ()
  | Named named ->
    if Sys.file_exists (Machine_checkpoint.path ~dir named) then
      check_previous_autosave_consent ~dir consent
    else Ok ()
;;

(* Whether a restored machine starts with the autosave it finds already kept.
   The autosave's own machine does: it carries on the history whose last save
   is that file, so its autosaves replace the autosave and the previous
   autosave stays as uninterrupted play leaves it. Every other restored
   machine keeps the autosave in [autosave_prev_slot] with its first save, as
   a loaded one does. *)
let previous_kept_on_restore = function
  | Current_autosave -> true
  | Previous_autosave | Named _ -> false
;;

(* What a restore does to the resume mark before it installs the machine. The
   autosave's own machine continues the history the mark records, so the mark
   stays as it is. Any other restored machine is not what the autosave holds,
   so the mark goes, and comes back with that machine's first autosave. *)
let clear_mark_on_restore ~dir = function
  | Current_autosave -> Ok ()
  | Previous_autosave | Named _ -> remove_resume_mark_for_install ~dir
;;

let prepare_restore ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of =
  let classified = classify_slot slot in
  let slot = checkpoint_slot classified in
  let* () = require_activity () in
  let restore_slot_writes, restore_previous_writes =
    locked (fun () ->
      ( checkpoint_write_count (Machine_checkpoint.path ~dir slot)
      , checkpoint_write_count (Machine_checkpoint.path ~dir autosave_prev_slot) )) in
  let* () = check_restore_consent ~dir classified previous_autosave in
  let* checkpoint = match Machine_checkpoint.read ~dir slot ~machine:Machine_checkpoint.Dos
      ~format:checkpoint_format with
    | Ok checkpoint -> Ok checkpoint
    | Error (Machine_checkpoint.Unreadable message) -> Error (Unreadable message)
    | Error
        ((Machine_checkpoint.No_slot _
         | Machine_checkpoint.Other_machine _
         | Machine_checkpoint.Other_format _
         | Machine_checkpoint.Corrupt _) as e) -> Error (Checkpoint_refused e) in
  let* meta = meta_of_json checkpoint.Machine_checkpoint.meta in
  let* m, sound = match Dos_snapshot.restore checkpoint.machine_bytes with
    | Ok m -> Ok (m, attach_observers m)
    | Error e -> Error (Checkpoint_refused (snapshot_error_to_checkpoint_error e)) in
  let kept = kept_of_mounted m in
  let lines = String.concat ""
      (List.map (fun e -> Yojson.Safe.to_string (entry_json e) ^ "\n") meta.saved_ledger) in
  let entries = List.rev meta.saved_ledger in
  let saves_dir = saves_dir_of meta.saved_saves in
  try
    Fs_compat.mkdir_p ledger_dir;
    let temporary,channel = Filename.open_temp_file ~temp_dir:ledger_dir ".restore-ledger-" ".tmp" in
    let transferred = ref false in
    Fun.protect ~finally:(fun () ->
      close_out_noerr channel;
      if not !transferred then remove_restore_stage temporary)
      (fun () ->
        output_string channel lines;
        close_out channel;
        let prepared = Atomic.make (Some {
          restore_machine=m;restore_sound=sound;restore_kept=kept;restore_meta=meta;restore_entries=entries;
          restore_staged_ledger=temporary;restore_ledger_path=Filename.concat ledger_dir "ledger.jsonl";
          restore_saves_dir=saves_dir;restore_checkpoint_dir=dir;restore_slot=classified;
          restore_slot_writes;restore_previous_writes}) in
        transferred := true;
        Ok prepared)
  with
  | Sys_error message -> Error (Unreadable message)
  | Unix.Unix_error (error,operation,path) ->
      Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
  | Eio.Io _ as exn ->
      Error (Unreadable (Printexc.to_string exn))
;;

(* The commit itself, under the lock, once the caller's activity and admission
   checks passed. [controller] holds the restored machine: the caller who asked
   for it, or nobody for a worker's start. [by] names who did it on the
   activity feed. The caller's cleanup and this commit atomically compete for
   the one payload; cleanup can never unlink a staged file already owned here. *)
let commit_admitted ~controller ~by prepared ~announce =
  match Atomic.exchange prepared None with
  | None -> Error (Invalid_request "DOS restore preparation was already consumed or discarded")
  | Some owned ->
    Fun.protect ~finally:(fun () -> remove_restore_stage owned.restore_staged_ledger)
      (fun () ->
        let slot = checkpoint_slot owned.restore_slot in
        if checkpoint_write_count (Machine_checkpoint.path ~dir:owned.restore_checkpoint_dir slot)
           <> owned.restore_slot_writes
        then
          Error (Invalid_request (Printf.sprintf
            "DOS checkpoint %s was saved again during restore preparation; request the restore again"
            (Machine_checkpoint.slot_to_string slot)))
        else if checkpoint_write_count
                  (Machine_checkpoint.path ~dir:owned.restore_checkpoint_dir autosave_prev_slot)
                <> owned.restore_previous_writes
        then
          Error (Invalid_request
            "the previous autosave changed during restore preparation; request the restore again")
        else
        let meta = owned.restore_meta in
        let st = {m=owned.restore_machine; steps=meta.saved_steps; program=meta.saved_program;
          ledger_path=owned.restore_ledger_path; entries=owned.restore_entries;
          saves_dir=owned.restore_saves_dir;checkpoint_dir=owned.restore_checkpoint_dir;
          kept=owned.restore_kept;controller;
          incarnation=Random_id.uuid_v7 ();
          previous_kept=previous_kept_on_restore owned.restore_slot;
          resume_marked=false; sound=owned.restore_sound} in
        (* Read before anything changes: the core's readers can raise, and a
           machine must not be published, nor the mark removed, for a commit
           that then fails. *)
        let observation = observe st in
        match clear_mark_on_restore ~dir:owned.restore_checkpoint_dir owned.restore_slot with
        | Error message -> Error (refused_for_mark ~nothing_was:"restored" message)
        | Ok () ->
        (* The checkpoint's ledger replaces the file. At a worker's start this
           drops any keys a killed process appended after its last autosave;
           what those keys did to the guest died with that process too, so the
           ledger and the machine still agree. *)
        match Sys.rename owned.restore_staged_ledger owned.restore_ledger_path with
        | exception Sys_error message -> Error (Unreadable message)
        | () ->
          state := Some st;
          mark_change ();
          note_activity ~who:by ("restore " ^ Machine_checkpoint.slot_to_string slot);
          announce ();
          Ok observation)
;;

let commit_restore ~who prepared ~announce =
  (* After admission the lock covers revalidation and publication only. *)
  locked (fun () ->
    let* () = require_activity () in
    let* () = match !state with None -> Ok () | Some st -> refuse_other st ~who in
    commit_admitted ~controller:(pad_after_install ~who) ~by:who prepared ~announce)
;;

let restore ~who ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of ~announce =
  let* prepared = prepare_restore ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of in
  Fun.protect ~finally:(fun () -> discard_prepared_restore prepared)
    (fun () -> commit_restore ~who prepared ~announce)
;;

type resume =
  | Nothing_to_resume
  | Machine_loaded
  | Resumed of observation
  | Not_resumed of error
  | Resume_raised of string

(* Who did it, on the activity feed: nobody asked for this machine, and no
   Keeper's name is put on what a worker does as it starts. *)
let worker_start = "worker start"

(* The restore of the autosave a caller would make, admitted only with no
   machine loaded: nobody asked, so nobody's machine is replaced. The checks
   run in this order: a loaded machine, then the resume mark, then the file,
   and only then activity and the file's contents, so a loaded machine wins
   over everything and a missing mark or file is always a quiet
   [Nothing_to_resume]. The consent argument is never consulted for this slot
   ([check_restore_consent]). The restore runs inside the worker before it
   serves, so an exception from it is reported as [Resume_raised] and never
   ends the worker; cancellation goes on unwinding. *)
let resume_autosave ~dir ~ledger_dir ~saves_dir_of =
  let attempt () =
    if locked (fun () -> Option.is_some !state) then Machine_loaded
    else if not (Sys.file_exists (resume_mark_path ~dir)) then Nothing_to_resume
    else if not (Sys.file_exists (Machine_checkpoint.path ~dir autosave_slot)) then
      Nothing_to_resume
    else
      match
        prepare_restore ~dir ~slot:autosave_slot ~previous_autosave:Keep_previous_autosave
          ~ledger_dir ~saves_dir_of
      with
      | Error (Checkpoint_refused (Machine_checkpoint.No_slot _)) -> Nothing_to_resume
      | Error
          (( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _
           | Unreadable _ | Held_by _ | Guest_fault _ | Unsaveable _
           | Checkpoint_refused
               ( Machine_checkpoint.Unreadable _ | Machine_checkpoint.Other_machine _
               | Machine_checkpoint.Other_format _ | Machine_checkpoint.Corrupt _ )
           | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) as error) ->
        Not_resumed error
      | Ok prepared ->
        Fun.protect ~finally:(fun () -> discard_prepared_restore prepared) (fun () ->
          locked (fun () ->
            match require_activity () with
            | Error error -> Not_resumed error
            | Ok () ->
              (match !state with
               | Some _ -> Machine_loaded
               | None ->
                 (match
                    commit_admitted ~controller:None ~by:worker_start prepared ~announce:ignore
                  with
                  | Ok observation -> Resumed observation
                  | Error error -> Not_resumed error))))
  in
  let resumed =
    match attempt () with
    | resumed -> resumed
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> Resume_raised (Printexc.to_string exn)
  in
  let failed reason =
    locked (fun () ->
      note_activity ~who:worker_start
        ("restore " ^ Machine_checkpoint.slot_to_string autosave_slot ^ " failed: " ^ reason))
  in
  (match resumed with
   | Not_resumed error -> failed (error_to_string error)
   | Resume_raised exn -> failed ("the restore raised " ^ exn)
   | Nothing_to_resume | Machine_loaded | Resumed _ -> ());
  resumed
;;

let checkpoints listing ~dir =
  match Machine_checkpoint.list listing ~dir with
  | Ok page -> Ok page
  | Error message -> Error (Unreadable message)
;;

(* ---------- introspection ---------- *)

(* An address the machine has: 0 to [last_address]. The only way to make one
   is [address_of_int], so [peek] cannot be handed a sentinel. *)
type address = int

let address_of_int n =
  if n < 0 || n > last_address then
    Error (Invalid_request (Printf.sprintf "address must be 0..0x%X, got %d" last_address n))
  else Ok n
;;

let address_to_int address = address

let peek ~address ~length =
  with_machine (fun st ->
    if length < 1 || length > peek_max_bytes then
      Error
        (Invalid_request
           (Printf.sprintf "length must be 1..%d, got %d" peek_max_bytes length))
    else begin
      let b = Buffer.create (length * 2) in
      for i = 0 to length - 1 do
        Buffer.add_string b
          (Printf.sprintf "%02x" (Dos_machine.mem_read st.m ((address + i) land last_address)))
      done;
      Ok (Buffer.contents b)
    end)
;;

let ledger () =
  locked (fun () ->
    match !state with
    | None -> []
    | Some st -> List.rev st.entries)
;;

end

module New = struct
(* The workspace DOS machine and its input ledger. See dos_lane.mli. *)

module Pad = Machine_pad_laws
module Saves = Dos_save_laws

type observation = {
  steps : int;
  video_mode : int;
  width : int;
  height : int;
  cs : int;
  ip : int;
  psp : int;
  exited : bool;
  exit_code : int;
  halted : bool;
  waiting_for_key : bool;
  ticks : int;
  screen_text : string;
  frame_nonblack : int;
  frame_ascii : string;
  program : string option;
  saves_name : string option;
  controller : string option;
  files : string list;
}

type entry = { at_step : int; who : string; key_name : string }

type autosave_status = { program : string; steps : int; saved_by : string; mtime : float }

type autosave_lookup =
  | No_autosave
  | Autosave of autosave_status
  | Autosave_unreadable of string

(* What a slot holds, as far as it can be said: its status, or that the file
   is there and will not read. *)
type held_autosave =
  | Held of autosave_status
  | Held_unreadable of string

(* A new incarnation's first autosave copies the autosave to the
   previous-autosave slot, so it replaces what that slot held. A load, or a
   restore of a named slot, starts such an incarnation: it is the act that
   discards the previous autosave, and it is the consent for that act that is
   asked for. With no previous autosave nothing is discarded: the autosave
   moves to the slot and survives there. A restore of either autosave slot
   discards nothing and is not asked ([Saves.restore_would_lose]). *)
type previous_autosave_consent = Saves.consent =
  | Keep_previous_autosave
  | Discard_previous_autosave

type error =
  | Activity_disabled
  | Activity_unobserved
  | No_machine
  | Invalid_request of string
  | Unreadable of string
  | Held_by of string
  | Guest_fault of string
  | Unsaveable of string
  | Checkpoint_refused of Machine_checkpoint.error
  | Other_program of { expected : string; loaded : string }
  | Would_discard_previous_autosave of held_autosave Saves.discard
  | No_room of Machine_checkpoint.no_room

let error_to_string = function
  | Activity_disabled -> "machines.dos is off; enable it before new machine work"
  | Activity_unobserved -> "Machine activity configuration is unavailable"
  | No_machine -> "no DOS machine is loaded"
  | Invalid_request message -> message
  | Unreadable message -> message
  | Held_by holder ->
    Printf.sprintf
      "%s holds the controller, so nothing was done: wait until they pass it with \
       masc_dos_pass. masc_dos_screen needs no controller"
      holder
  | Guest_fault message ->
    "the program ran something this machine does not implement, and stopped there: "
    ^ message
  | Unsaveable message -> "the machine cannot be checkpointed right now, so nothing was written: " ^ message
  | Checkpoint_refused e -> Machine_checkpoint.error_to_string e
  | Other_program { expected; loaded } ->
    Printf.sprintf "%s is loaded now, not %s, so nothing was pressed" loaded expected
  | Would_discard_previous_autosave { Saves.previous = Held s; current = _ } ->
    Printf.sprintf
      "the previous autosave (%s, %d steps, saved by %s) would be replaced, so nothing was done"
      s.program s.steps s.saved_by
  | Would_discard_previous_autosave { Saves.previous = Held_unreadable reason; current = _ } ->
    Printf.sprintf
      "the previous autosave file cannot be read (%s) and would be replaced, so nothing was done"
      reason
  | No_room (Machine_checkpoint.Full ({ kept; cap } as full)) ->
    Printf.sprintf
      "%d named slots are saved and this machine keeps %d, so nothing was written: save over \
       a name already kept, or delete %d of them with masc_dos_delete (masc_dos_restore with \
       no slot lists them)"
      kept (cap :> int) (Machine_checkpoint.to_free full)
  | No_room (Machine_checkpoint.Uncounted message) ->
    "the saved slots cannot be counted, so nothing was written: " ^ message
;;

open Result.Syntax
let activity_observer : (unit -> Machine_configuration.activity) option Atomic.t = Atomic.make None
let install_activity_observer observer = Atomic.set activity_observer observer
let activity () = match Atomic.get activity_observer with
  | None -> Machine_configuration.Unobserved
  | Some observe -> observe ()
let require_activity () = match activity () with
  | Machine_configuration.Enabled -> Ok ()
  | Disabled -> Error Activity_disabled
  | Unobserved -> Error Activity_unobserved

(* A call consumes at most this many machine execution steps, including
   idle waits. Actual guest instruction counts are reported separately. *)
let max_steps_per_call = 4_000_000

(* A DOS program reaches its title screen in its own time. This is the budget
   for getting there; the load stops earlier if the program asks for a key. *)
let boot_steps = 6_000

let peek_max_bytes = 256

(* How many keys one call may name. The ceiling above bounds the machine's
   time, but not a call's work: a program that has exited runs no
   instructions, so without this a 100,000-character masc_dos_type would
   still walk 100,000 keys and write 100,000 ledger lines. A DOS program asks
   for a name, a number or a path. config/tools/masc_dos_press.toml and
   masc_dos_type.toml declare the same two numbers to the caller. *)
let max_keys_per_call = 64
let max_text_length = 256

(* ---------- which core ---------- *)

type core = {
  source_digest : string;
  pinned_source_digest : string;
  matches_pin : bool;
}
[@@deriving yojson]

(* The digest ocaml-dos reports for the sources at OCAML_DOS_SHA in
   scripts/opam-pin-external-deps.sh. Bump the two together: CI links the
   pinned core, and test_dos_tools checks that the linked digest equals this
   one, so a SHA bumped alone turns that test red with the new digest in its
   message. Read the digest of a commit from its build:
   _build/default/lib/identity/dos_core_identity.ml. *)
let pinned_core_source_digest = "17d36f9828b6651e8c8d1ccb4e6ee2f5"

let core =
  { source_digest = Dos_core_identity.source_digest
  ; pinned_source_digest = pinned_core_source_digest
  ; matches_pin = String.equal Dos_core_identity.source_digest pinned_core_source_digest
  }

(* What the autosave at the end of a call did. [Not_attempted] is the value a
   [ran] starts with, and the one a program that has exited keeps: there is
   nothing left to resume. *)
type autosave =
  | Not_attempted
  | Autosaved
  | Autosave_failed of string

type ran = {
  steps_run : int;
  instructions_run : int;
  elapsed_cycles : int;
  settled : bool;
  input_requests : int;
  keys_pressed : int;
  unsaved : string list;
  autosave : autosave;
}

(* How a load's boot ended. The machine is installed and the loader holds the
   controller either way, so a guest fault during boot is a result, not an
   error: an error tells the caller nothing was loaded. *)
type boot_fault =
  | Unimplemented_instruction of string
  | Core_exception of string

type boot =
  | Booted of ran
  | Boot_faulted of boot_fault

(* What a manual save found in its slot. Reads like [autosave_lookup]: a file
   that is there and will not read is its own answer. *)
type replaced =
  | Fresh_slot
  | Replaced of autosave_status
  | Replaced_unreadable of string

(* How far the machine runs between two screen readings. Measured on ZZT: the
   repaint that follows a key finishes inside one of these. *)
let settle_chunk = 300

(* How many of those readings must find the keyboard polled and empty, with no
   new screen since the first of them, before a call hands the screen back as
   settled. Measured on 삼국지3 with tools/dos_settle_replay over 1,116 replayed
   keys: the game polls the keyboard over a still message and then goes on by
   itself, after six readings or after twenty to twenty-two. Eight stopped
   in front of the next screen for 6.1% of the keys that came to rest;
   twenty-four, two readings past the longest pause seen, for 0.8%. The cost
   is a screen that keeps moving: 8.4% of keys, against 3.9%, run to the
   call's step budget and come back unsettled. *)
let rest_readings = 2

type sound_clip = { origin : int; first_sample : int; rate : int; pcm : string }

type recorder = sound_clip Machine_pcm.t

type machine = {
  m : Dos_machine.t;
  mutable steps : int;
  program : string;
  ledger_path : string;
  mutable entries : entry list;  (* newest first *)
  saves_dir : string;
  checkpoint_dir : string;
      (* Where this machine's autosave goes: the directory [save] and
         [restore] read named checkpoints from. *)
  kept : (string, string) Hashtbl.t;
      (* DOS name -> the contents last known to be on disk, either in the
         inventory or in [saves_dir]. A file whose mounted contents differ
         from this is one the program wrote since. *)
  mutable controller : string option;
      (* Who may move this machine's time. See [with_control]. *)
  incarnation : string;
      (* A fresh identity per load: an observer holding an older one knows
         the machine it read was replaced, even when the step count is back
         where it was. *)
  mutable notes : Saves.notes;
      (* What this machine knows about the autosave files and the resume mark.
         [Saves] decides from it what the next autosave may write over; only
         [carry_out] and an install change it. *)
  sound : recorder;
      (* Made with the machine by [attach_observers]: a load, a restore and an
         eject each start a new incarnation, and none carries samples over. *)
}

let state : machine option ref = ref None
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

type change_mark = { count : int; incarnation : string }

(* The machine change counter a spectator compares against, one per process,
   written only while holding [lock]. It is not [steps]: a guest fault raises
   out of the core before [steps] moves, so a faulting run can leave [steps]
   where it was while the attempt still happened. [running] marks every
   completed run, including a guest fault, in one place. A call refused
   before running leaves the count alone. A load also marks when it installs
   the new machine, an eject marks when it drops it, and nothing resets the
   count, so one value never names two screens while the server runs.

   [published] also records when a run holds the lock. A spectator may answer
   unchanged from a Stable mark, but a Running mark must wait for the final
   frame even when its count matches [since]. *)
let change_count = ref 0
type 'mark publication = 'mark Machine_live_publication.t =
  | No_screen
  | Stable of 'mark
  | Running of 'mark
type published_state = change_mark publication
let published : published_state Atomic.t = Atomic.make No_screen

let publish make =
  Atomic.set published
    (match !state with
     | None -> No_screen
     | Some st -> make { count = !change_count; incarnation = st.incarnation })
;;

let publish_stable () = publish (fun mark -> Stable mark)
let publish_running () = publish (fun mark -> Running mark)
let mark_change () = incr change_count; publish_stable ()
let current_publication () = Atomic.get published

(* A short spectator feed of what a Keeper did to this Lane -- one line per
   call -- not the replay ledger on [machine.entries], which only presses
   belong to and which a checkpoint replays for continuity.

   Read lock-free, like [published]: [with_control]/[with_machine] hold
   [lock] for the emulation itself, not just a state swap -- up to
   [max_steps_per_call] (about 170ms, this file's own measurement) -- and the
   live HTTP route reads this from the fast path that answers without a
   locked read at all, on the server's main fiber. A [Mutex.protect] there
   could stall on a press or step in flight; [Atomic.get] cannot.

   Written only from call sites that already hold [lock], same as
   [published]'s writes, so the two are never torn relative to each other.
   Capped by {!Machine_action_feed.push} rather than kept whole. It outlives an
   eject on purpose -- "who ejected it" is itself an answer a spectator
   watching the screen go blank wants -- and is never otherwise reset: a load
   or restore is one more line on the same feed, not a new one, so the
   Lane's timeline reads as continuous. *)
let activity_feed : Machine_action_feed.entry list Atomic.t = Atomic.make []

let note_activity ~who action =
  Atomic.set activity_feed
    (Machine_action_feed.push { Machine_action_feed.at = Time_compat.now (); who; action } (Atomic.get activity_feed))
;;

let recent_activity () = Atomic.get activity_feed

(* ---------- INT 진입 흔적 ----------

   코어의 on_int 관찰자(ocaml-dos #243)가 게스트의 INT 진입마다 남기는
   고정 길이 흔적. 어떤 INT 에서 길이 갈렸는지가 레인 안에서만 재현되는
   결함을 잡는 관측의 마지막 조각이다 — dosboot 의 --int-trace 는 명령
   흐름을 지켜보지만, 레인은 자기 실행 반복(run_until) 안에서 같은 것을
   볼 수 없어 이 훅으로 같은 시야를 얻는다. 계기: 대항해시대2 한국
   재발매(1999) 가 같은 코어와 같은 파일로 dosboot 에서는 타이틀까지
   가는데 레인에서만 OPEN.EXE 의 디스크에러 길로 빠지는 발산(2026-11-22
   조사, 재현 절차는 그날의 handoff 기록).

   [lock] 안에서만 쓴다 — 기계는 오직 레인 호출로만 돌고 on_int 는 그
   호출 안에서만 울린다. 읽기([masc_dos_screen] include_ints)도 같은
   잠금 아래다. 흔적은 eject 도 살아남는다: 실패 직후의 관측이 목적이고
   "비어 있던 화면이 왜 비었는가"는 직전 기계의 마지막 호출이 대답한다. *)
type int_entry = { int_vector : int; int_ax : int; int_bx : int; int_cx : int; int_dx : int }

let int_trail_length = 64
let int_trail : int_entry option array = Array.make int_trail_length None
let int_trail_next = ref 0
let int_trail_count = ref 0

let record_int ~vector ~ax ~bx ~cx ~dx =
  Array.set int_trail !int_trail_next
    (Some { int_vector = vector; int_ax = ax; int_bx = bx; int_cx = cx; int_dx = dx });
  int_trail_next := (!int_trail_next + 1) mod int_trail_length;
  if !int_trail_count < int_trail_length then incr int_trail_count
;;

(* 오래된 것부터. 고정 길이 링의 [Some] 칸만 모은다 — [count] 는 채운
   칸 수와 같아 전체 함수다. *)
let recent_ints () =
  let start = (!int_trail_next - !int_trail_count + int_trail_length) mod int_trail_length in
  List.filter_map
    (fun i -> int_trail.((start + i) mod int_trail_length))
    (List.init !int_trail_count Fun.id)
;;

let recent_ints_json () =
  `List
    (List.map
       (fun e ->
          `Assoc
            [ ("vector", `Int e.int_vector)
            ; ("ax", `Int e.int_ax)
            ; ("bx", `Int e.int_bx)
            ; ("cx", `Int e.int_cx)
            ; ("dx", `Int e.int_dx) ])
       (recent_ints ()))
;;

(* 스냅숏은 관찰자도 소리도 싣지 않으므로 기계가 만들어지는 두 지점 — 로드의
   [Dos_machine.create] 와 복원의 [Dos_snapshot.restore] — 에서 각각 단다.
   소리는 그때의 사이클을 표본 0 의 자리로 삼는다(Dos_audio.create ~start).
   표본은 기계가 간 길을 바꾸지 않는다. *)
let attach_observers m =
  Dos_machine.on_int m record_int;
  Dos_machine.start_audio m ~rate:Dos_audio.opl2_rate;
  let origin = Cpu86.cycles (Dos_machine.cpu_of m) in
  Machine_pcm.create ~clip:(fun ~first_sample ~pcm ->
    { origin; first_sample; rate = Dos_audio.opl2_rate; pcm })

(* The most samples one observation can carry, from the worker's reply limit.
   [Some n] with [n <= 0] drops every waiting sample. [None] keeps every
   waiting sample. *)
let sound_keep : int option Atomic.t = Atomic.make None
let install_sound_keep keep = Atomic.set sound_keep keep

let record_sound st =
  match Dos_machine.take_audio st.m with
  | Some pcm -> Machine_pcm.record st.sound ~keep:(Atomic.get sound_keep) pcm
  | None -> invalid_arg "Dos_lane: a machine's sound starts when the machine is made"

let seal_sound st ~count = Machine_pcm.seal st.sound ~count

(* 도구 스레드가 부르는 읽기 입구. 기록은 레인 잠금 안에서만 일어나므로
   읽기도 같은 잠금을 짧게 잡는다 — 잠금 없이 읽으면 진행 중인 실행의
   링 쓰기와 경합한다. 잠금을 이미 잡은 경로에서 부르면 안 된다. *)
let int_trail_json () = locked recent_ints_json

(* ---------- the slots ---------- *)

(* The one slot autosave writes to. A literal that never fails
   [Machine_checkpoint.slot_of_string] -- "autosave" is 8 lowercase letters --
   parsed once here so every caller shares the same validated value instead
   of a string repeated at each call site. *)
let autosave_slot =
  match Machine_checkpoint.slot_of_string "autosave" with
  | Ok s -> s
  | Error message -> failwith message
;;

(* Where a new incarnation's first autosave copies whatever [autosave_slot]
   already held, before writing its own state there. That prior file is
   another history's last autosave, and a fresh load's or a named restore's
   first write must not erase it silently. *)
let autosave_prev_slot =
  match Machine_checkpoint.slot_of_string "autosave-prev" with
  | Ok s -> s
  | Error message -> failwith message
;;

(* A slot name is either one the lane writes itself or one a caller chose. A
   manual save may only take the second kind: [masc_dos_save slot=autosave]
   used to replace the file every load and restore offers back, with no
   confirmation. Names are compared without case because a case-folding
   filesystem maps "AUTOSAVE" onto autosave.ckpt. *)
type named_slot = Machine_checkpoint.slot

let classify_slot slot : named_slot Saves.slot =
  let name = String.lowercase_ascii (Machine_checkpoint.slot_to_string slot) in
  if String.equal name (Machine_checkpoint.slot_to_string autosave_slot) then Current_autosave
  else if String.equal name (Machine_checkpoint.slot_to_string autosave_prev_slot) then
    Previous_autosave
  else Named slot
;;

(* The file a classified slot names. A lane-owned slot names its canonical
   file however the caller spelled it: on a case-sensitive filesystem
   "AUTOSAVE.ckpt" is another file, and on a case-folding one a write counter
   keyed by that spelling would miss the lane's own writes to autosave.ckpt. *)
let checkpoint_slot : named_slot Saves.slot -> Machine_checkpoint.slot = function
  | Named named -> named
  | Current_autosave -> autosave_slot
  | Previous_autosave -> autosave_prev_slot
;;

(* How many times this lane replaced each checkpoint file, keyed by its path,
   written only while holding [lock]. A restore reads its slot outside the
   lock; it records this count first and commit refuses when a lane save
   replaced the slot in between, so the restored machine is never older than
   the checkpoint the slot now holds. A path this lane never wrote counts 0. *)
let checkpoint_writes : (string, int) Hashtbl.t = Hashtbl.create 8

let checkpoint_write_count path =
  Option.value ~default:0 (Hashtbl.find_opt checkpoint_writes path)

let mark_checkpoint_write path =
  Hashtbl.replace checkpoint_writes path (checkpoint_write_count path + 1)

(* Copies what [autosave_slot] holds to [autosave_prev_slot], so the file an
   incarnation's first autosave replaces survives it. A copy and not a rename:
   the autosave stays in place until the new one replaces it atomically, so a
   copy that fails, or a write that fails after it, leaves the autosave as it
   was. Nothing here is swallowed. No file at [autosave_slot] means there is
   nothing to keep. The copy is made from the lane's own file and not read as
   a checkpoint, so one this server cannot decode is kept like any other. *)
let keep_previous_autosave ~dir =
  if not (Sys.file_exists (Machine_checkpoint.path ~dir autosave_slot)) then Ok ()
  else
    match
      Machine_checkpoint.copy ~dir ~from:autosave_slot ~to_:autosave_prev_slot
    with
    | Ok () ->
      mark_checkpoint_write (Machine_checkpoint.path ~dir autosave_prev_slot);
      Ok ()
    | Error message -> Error message
;;

(* ---------- the resume mark ----------

   A file beside the autosave that records one durable fact: the autosave holds
   the running machine's latest state. A worker that starts restores the
   autosave only when the mark is there ([resume_autosave]). It is a record,
   not a gate on Keepers: nothing a Keeper asks for is refused by it. Without
   it a restart cannot tell the autosave of a machine that was still running
   from one a machine left behind when it was ejected, exited or faulted, and
   would bring that machine back; an exited program's stale mounted file would
   then overwrite a newer game save in its saves directory, a loss
   uninterrupted play never has.

   A machine writes the mark after a successful autosave, once until it next
   removes it. It is removed whenever the autosave stops holding what the
   machine is: a load or a restore of another slot installs a different
   machine, the program exits, an autosave fails, a run ends without one (a
   guest fault, a ledger that will not take a line, an exception), or the
   machine is ejected. The name has no checkpoint extension, so no listing of
   the directory shows it as a slot. *)
let resume_mark_path ~dir = Filename.concat dir "autosave.current"

let set_resume_mark ~dir =
  Fs_compat.save_file_atomic (resume_mark_path ~dir)
    "the autosave holds the running machine's latest state\n"
;;

(* No file, or no directory for it to be in: either way there is no mark. *)
let drop_resume_mark ~dir =
  match Unix.unlink (resume_mark_path ~dir) with
  | () -> Ok ()
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, path) -> Error (path ^ ": " ^ Unix.error_message error)
;;

(* Carries out what [Saves] asks of the files in [dir], one deed after another,
   and tells it how each went. The notes of a step are taken down before its
   deed, so a deed that raises leaves them right. [write] saves the machine to
   the autosave. *)
let rec carry_out ~dir ~write ~note = function
  | Saves.Say (notes, answer) ->
    note notes;
    answer
  | Saves.Try (notes, deed, well, badly) ->
    note notes;
    let result =
      match deed with
      | Saves.Keep_autosave -> keep_previous_autosave ~dir
      | Saves.Write_autosave -> write ()
      | Saves.Set_mark -> set_resume_mark ~dir
      | Saves.Drop_mark -> drop_resume_mark ~dir
    in
    (match result with
     | Ok () -> carry_out ~dir ~write ~note well
     | Error message -> carry_out ~dir ~write ~note (badly message))
;;

(* [plan] before the machine is replaced or ejected, or after a run that ended
   without an autosave. The answer is why the resume mark is still there. *)
let leave ~dir plan =
  let notes =
    match !state with
    | Some st -> st.notes
    | None -> Saves.first_notes None
  in
  carry_out ~dir
    ~write:(fun () -> Error (error_to_string No_machine))
    ~note:(fun notes -> Option.iter (fun st -> st.notes <- notes) !state)
    (plan notes)
;;

let mark_not_removed message =
  "the mark that lets a restart resume the autosave could not be removed, so a restart \
   would bring that autosave back: "
  ^ message
;;

(* A load, a restore of another slot, or an eject removes the mark before it
   changes the machine. If the mark stays, a restart would bring back the
   machine that call replaced, so the call is refused and nothing changes. *)
let refused_for_mark ~nothing_was message =
  Unreadable
    (Printf.sprintf
       "the mark that lets a restart resume the autosave could not be removed, so nothing \
        was %s (a restart would bring back the machine running now): %s"
       nothing_was message)
;;

(* [reason] with why the mark is still there, so a removal that fails is
   reported beside what made it necessary and never dropped. *)
let reason_and_mark reason = function
  | None -> reason
  | Some message -> reason ^ "; " ^ mark_not_removed message
;;

let with_machine f =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st -> f st)
;;

(* The controller is the hotseat's pad. A hotseat game such as 삼국지3 asks
   each human ruler in turn at the same keyboard; on one shared machine a
   second Keeper's keys land in whoever's turn is on screen. The MSX lane had
   no such hand-off, and Keepers there swapped the program and restored slots
   under each other mid-campaign.

   Whoever moves the machine first holds it; everyone else is refused before
   anything happens and can still watch. The holder hands it on with [pass].
   A refused call takes nothing. *)
(* A call that runs the guest can fail two ways that are not the caller's
   arguments: the core meets an instruction it does not implement (ocaml-dos
   raises rather than misbehave quietly), or the ledger file will not take a
   line. Both come back as errors, not exceptions out of the tool. *)
(* A run's samples join [st.sound] before the count moves, so the clip sealed
   at the new count holds them. A run that raises leaves its samples in the
   core, and the next run's take carries them. *)
let running st f =
  publish_running ();
  let result =
    match f () with
    | result -> result
    | exception Cpu86.Unsupported message -> Error (Guest_fault message)
    | exception Sys_error message -> Error (Unreadable message)
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      mark_change ();
      Printexc.raise_with_backtrace exn backtrace
  in
  record_sound st;
  (match result with
   | Ok _ | Error (Unreadable _ | Guest_fault _) -> mark_change ()
   | Error
       ( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
       | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) ->
     publish_stable ());
  result
;;

let refuse_other st ~who =
  match Pad.held_by_another st.controller who with
  | Some holder -> Error (Held_by holder)
  | None -> Ok ()
;;

(* Who holds a machine that [who] loads or restores in place of this one. *)
let pad_after_install ~who =
  Pad.after_call (Option.bind !state (fun (st : machine) -> st.controller)) who Play Ran
;;

let with_control ~who f =
  let* () = require_activity () in
  with_machine (fun st ->
    match refuse_other st ~who with
    | Error e -> Error e
    | Ok () ->
      (* Taken before the call so the observation it returns names the new
         holder, and given back if the call is refused. *)
      let before = st.controller in
      let pad_if ending = Pad.after_call before who Play ending in
      st.controller <- pad_if Ran;
      let result =
        match running st (fun () -> f st) with
        | result -> result
        | exception exn ->
          (* Not one of the outcomes [running] types, so nothing says the call
             ran. The caller is about to be told it failed, and must not be
             left holding the pad for a call it was told did nothing. The
             guest may have moved without an autosave, so the mark goes; a
             removal that fails goes on the activity feed, since the
             exception is the answer. *)
          let backtrace = Printexc.get_raw_backtrace () in
          st.controller <- pad_if Nothing_happened;
          Option.iter
            (fun message -> note_activity ~who (mark_not_removed message))
            (leave ~dir:st.checkpoint_dir Saves.leave);
          Printexc.raise_with_backtrace exn backtrace
      in
      match result with
      | Ok _ -> result
      (* The call ran and ended without an autosave: the machine may have
         moved past it, so the autosave no longer holds what it is. *)
      | Error (Unreadable message) ->
        Error (Unreadable (reason_and_mark message (leave ~dir:st.checkpoint_dir Saves.leave)))
      | Error (Guest_fault message) ->
        Error (Guest_fault (reason_and_mark message (leave ~dir:st.checkpoint_dir Saves.leave)))
      | Error
          ( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
          | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) ->
        st.controller <- pad_if Nothing_happened;
        result)
;;

(* ---------- observation ---------- *)

(* Graphics modes leave [screen_text] at whatever the text page last held, so
   a VGA game is invisible to the caller. Two summaries close that gap. Both
   read the frame the same way real hardware would: a pixel the raster has
   not written yet reads as black, never as an exception. *)
let luminance r g b = (r * 30 + g * 59 + b * 11) / 100

let frame_summaries m =
  let width, height = Dos_machine.frame_dims m in
  let rgb = Dos_machine.frame_rgb m in
  let byte i = if i < String.length rgb then Char.code rgb.[i] else 0 in
  let nonblack = ref 0 in
  let cols = max 1 (width / 8) and rows = max 1 (height / 16) in
  let ramp = " .:-=+*#%@" in
  let b = Buffer.create ((cols + 1) * rows) in
  for r = 0 to rows - 1 do
    for c = 0 to cols - 1 do
      let sum = ref 0 in
      let lit = ref false in
      for y = r * 16 to min (r * 16 + 15) (height - 1) do
        for x = c * 8 to min (c * 8 + 7) (width - 1) do
          let i = (y * width + x) * 3 in
          let r' = byte i and g' = byte (i + 1) and b' = byte (i + 2) in
          if r' > 8 || g' > 8 || b' > 8 then lit := true;
          sum := !sum + luminance r' g' b'
        done
      done;
      if !lit then incr nonblack;
      let avg = !sum / (8 * 16) in
      Buffer.add_char b ramp.[min 9 (avg * 10 / 256)]
    done;
    Buffer.add_char b '\n'
  done;
  (cols, rows, !nonblack, Buffer.contents b)
;;

(* The name the program's saves are kept under: masc_dos_load keeps them in
   a directory named after the inventory entry. *)
let saves_name_of st = Filename.basename st.saves_dir

let observe st =
  let m = st.m in
  let cpu = Dos_machine.cpu_of m in
  let width, height = Dos_machine.frame_dims m in
  let _cols, _rows, nonblack, ascii = frame_summaries m in
  {
    steps = st.steps;
    video_mode = Dos_machine.video_mode m;
    width;
    height;
    cs = Cpu86.seg cpu 1;
    psp = Dos_machine.psp_seg_of m;
    ip = Cpu86.dump_ip cpu;
    exited = Dos_machine.exited m;
    exit_code = Dos_machine.exit_code m;
    halted = Dos_machine.halted m;
    waiting_for_key = Dos_machine.kbd_waiting m;
    ticks = Dos_machine.tick_count m;
    screen_text = Dos_machine.screen_text_utf8 m;
    frame_nonblack = nonblack;
    frame_ascii = ascii;
    program = Some st.program;
    saves_name = Some (saves_name_of st);
    controller = st.controller;
    files = Dos_machine.mounted_names m;
  }
;;

(* ---------- ledger ---------- *)

let entry_json e : Yojson.Safe.t =
  `Assoc
    [ ("step", `Int e.at_step); ("who", `String e.who); ("key", `String e.key_name) ]
;;

(* The file first, then the list. A failed append -- a full disk, a mode
   changed under the process -- raises out of here before the key reaches the
   ring, so recording it first would leave a key in [ledger ()] that the guest
   never got and no file remembers. *)
let append_entry st e =
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_wronly ]
    0o644
    st.ledger_path
    (fun oc ->
      output_string oc (Yojson.Safe.to_string (entry_json e));
      output_char oc '\n');
  st.entries <- e :: st.entries
;;

(* ---------- time ---------- *)

let clamp_steps steps =
  if steps < 1 || steps > max_steps_per_call then
    Error
      (Invalid_request
         (Printf.sprintf "steps must be 1..%d, got %d" max_steps_per_call steps))
  else Ok steps
;;

(* [run_until] calls [stop] once per completed machine step, including idle
   wait clocks. Preserve that execution clock for the input ledger and its
   deterministic timing. The report separately counts guest instructions.
   Keep the clock aligned after a fault, before returning its original trace. *)
let run_counted st ~max_steps =
  let completed = ref 0 in
  match
    Dos_machine.run_until st.m ~max_steps ~stop:(fun _ ->
      incr completed;
      false)
  with
  | report ->
    st.steps <- st.steps + report.Dos_machine.machine_steps;
    report
  | exception fault ->
    let backtrace = Printexc.get_raw_backtrace () in
    st.steps <- st.steps + !completed;
    Printexc.raise_with_backtrace fault backtrace
;;

(* Runs the budget straight through, with nothing watching. *)
let advance_blind st ~budget =
  let before = Dos_machine.input_requests st.m in
  let report = run_counted st ~max_steps:budget in
  { steps_run = report.Dos_machine.machine_steps
  ; instructions_run = report.Dos_machine.instructions
  ; elapsed_cycles = report.Dos_machine.elapsed_cycles
  ; settled = false
  ; input_requests = Dos_machine.input_requests st.m - before
  ; keys_pressed = 0
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

(* When a run stops. The two watched ways read the machine once per
   [settle_chunk] and count a reading only when the guest found the keyboard
   ring empty since the one before. Neither proves that a game reached its next
   prompt: a transition that polls the keyboard over a still screen for longer
   than the rule waits looks the same. Callers can instead run an explicit
   machine-step allowance with [until_ready=false]. *)
type stop =
  | Budget_spent
  | Next_key
      (* The screen memory is the same as it was one reading ago. The poll
         alone can stop mid-repaint: a program in its own loop takes a key and
         asks for the next one 631 instructions later (measured on ZZT) while
         the repaint it started is still half-written. *)
  | At_rest
      (* [rest_readings] such readings since the last one that showed a screen
         this run had not shown before. A blinking prompt goes back and forth
         between screens already shown, so it is at rest too. A reading
         without a poll and without a new screen neither counts nor starts
         over: a program that halts between timer ticks polls once in about
         131,000 steps, and comes to rest after about 3,100,000. *)

(* Runs until [stops] answers true to a reading, or the budget is spent. *)
let advance_watching st ~budget ~stops =
  let m = st.m in
  let requests_before = Dos_machine.input_requests m in
  let ran = ref 0 and instructions = ref 0 and cycles = ref 0 in
  let settled = ref false in
  while (not !settled) && !ran < budget && not (Dos_machine.exited m) do
    let asked_before = Dos_machine.input_requests m in
    let report = run_counted st ~max_steps:(min settle_chunk (budget - !ran)) in
    ran := !ran + report.Dos_machine.machine_steps;
    instructions := !instructions + report.Dos_machine.instructions;
    cycles := !cycles + report.Dos_machine.elapsed_cycles;
    let asked = Dos_machine.input_requests m > asked_before in
    let complete = report.Dos_machine.machine_steps = settle_chunk in
    settled := stops ~asked ~complete ~screen:(Dos_machine.screen_digest m)
  done;
  { steps_run = !ran
  ; instructions_run = !instructions
  ; elapsed_cycles = !cycles
  ; settled = !settled
  ; input_requests = Dos_machine.input_requests m - requests_before
  ; keys_pressed = 0
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

let advance st ~budget ~stop =
  match stop with
  | Budget_spent -> advance_blind st ~budget
  | Next_key ->
    let previous = ref (Dos_machine.screen_digest st.m) in
    advance_watching st ~budget ~stops:(fun ~asked ~complete:_ ~screen ->
      let same = screen = !previous in
      previous := screen;
      asked && same)
  | At_rest ->
    let shown = ref [ Dos_machine.screen_digest st.m ] in
    let quiet = ref 0 in
    advance_watching st ~budget ~stops:(fun ~asked ~complete ~screen ->
      if not (List.mem screen !shown) then begin
        shown := screen :: !shown;
        quiet := 0
      end
      (* A short tail spends the remaining budget without earning a
         full reading toward rest. *)
      else if complete && asked then incr quiet;
      !quiet >= rest_readings)
;;

(* ---------- the program's own saves ---------- *)

(* A DOS game saves by writing a file, and Dos_machine keeps what the guest
   wrote only in its mount table. Without this a server restart, an eject or
   the next load took every campaign with it: the MSX 삼국지2 lane lost its
   Keepers' games that way. After every call that ran the guest, a file whose
   mounted contents differ from what is on disk is written to [saves_dir],
   and the next load of the same program mounts it over the inventory copy.

   A file the program deletes is not carried: the inventory copy comes back
   at the next load. None of the games this lane runs delete their saves. *)

(* A name a file may be kept under: one plain name, never a path or a drive.
   The inventory's names pass the same test, and so does every name a guest
   creates before it reaches [saves_dir] -- DOS accepts "/" as a separator,
   and a guest asked for a save name will take "../../X". *)
let escapes name =
  String.contains name '/'
  || String.contains name '\\'
  || String.contains name ':'
  || String.equal name ".."
  || String.starts_with ~prefix:"." name
;;

(* Writes every changed file and returns what did not reach disk, one line
   per file. A file is recorded as kept only once it is on disk, so a failed
   write is tried again after the next call. A name that is a path is never
   written; it is recorded as seen so it is reported once, not on every call. *)
let keep_writes st =
  List.filter_map
    (fun name ->
      match Dos_machine.read_mounted st.m name with
      | None -> None
      | Some now ->
        (match Hashtbl.find_opt st.kept name with
         | Some before when String.equal before now -> None
         | _ when escapes name ->
           Hashtbl.replace st.kept name now;
           Some (name ^ ": a path, not a file name; it stays in this machine only")
         | _ ->
           (match
              Fs_compat.mkdir_p st.saves_dir;
              Fs_compat.save_file_atomic (Filename.concat st.saves_dir name) now
            with
            | Ok () ->
              Hashtbl.replace st.kept name now;
              None
            | Error message -> Some (name ^ ": " ^ message)
            | exception Sys_error message -> Some (name ^ ": " ^ message)
            | exception Unix.Unix_error (error, operation, path) ->
              Some (name ^ ": " ^ operation ^ " " ^ path ^ ": " ^ Unix.error_message error)
            | exception (Eio.Io _ as exn) ->
              Some (name ^ ": " ^ Printexc.to_string exn))))
    (Dos_machine.mounted_names st.m)
;;

(* The lane's part of a checkpoint: what the machine bytes do not carry. The
   machine bytes are Dos_snapshot's and carry their own format; this number
   covers the meta beside them. Bump it by hand when [checkpoint_meta] changes
   shape or meaning -- a checkpoint of any other number is refused, and
   nothing reads an old one. *)
let checkpoint_format = 1

let checkpoint_meta st ~who : Yojson.Safe.t =
  `Assoc
    [ ("program", `String st.program)
    ; ("saves", `String (Filename.basename st.saves_dir))
    ; ("steps", `Int st.steps)
    ; ("saved_by", `String who)
    ; ("ledger", `List (List.rev_map entry_json st.entries))
    ]
;;

(* Writes the machine to [slot] under the lock the caller already holds. [save]
   and the autosave at the end of every run both go through here, so the two
   cannot disagree on what a checkpoint holds. *)
let write_checkpoint st ~who ~dir ~slot =
  let header =
    { Machine_checkpoint.machine = Machine_checkpoint.Dos
    ; format = checkpoint_format
    ; core = Dos_core_identity.source_digest
    }
  in
  match Dos_snapshot.save st.m with
  | Error e -> Error (Unsaveable (Dos_snapshot.save_error_to_string e))
  | Ok machine_bytes ->
    (match
       Machine_checkpoint.write ~dir slot header ~meta:(checkpoint_meta st ~who)
         ~machine_bytes
     with
     | Ok () ->
       mark_checkpoint_write (Machine_checkpoint.path ~dir slot);
       Ok ()
     | Error message -> Error (Unreadable message))
;;

(* The autosave at the end of a call that ran the guest to an answer. It runs
   under the machine's lock inside [ran_then_kept], so the state it writes is
   the one the call's observation reports and no other Keeper's call lands
   between the two.

   A fault, a refusal and an unreadable ledger never get here: the machine
   left by a fault faults again on its next step, and writing it would replace
   the last resume point that works. A program that has exited has nothing to
   resume. A failed write is reported in [ran.autosave] and never turns the
   call into an error, because the guest moved either way.

   [Saves.after_run] says what may be written: a new game's first autosave
   keeps the file it finds, and nothing is written when that copy fails. *)
let autosave_after st ~who =
  let write () =
    Result.map_error error_to_string
      (write_checkpoint st ~who ~dir:st.checkpoint_dir ~slot:autosave_slot)
  in
  match
    carry_out ~dir:st.checkpoint_dir ~write
      ~note:(fun notes -> st.notes <- notes)
      (Saves.after_run st.notes (Dos_machine.exited st.m))
  with
  | Saves.Saved -> Autosaved
  | Saves.Exited -> Not_attempted
  | Saves.Exited_still_marked message ->
    Autosave_failed ("the program has exited, and " ^ mark_not_removed message)
  | Saves.Not_kept (message, still_marked) ->
    Autosave_failed
      (reason_and_mark
         ("the previous autosave could not be kept, so nothing was written: " ^ message)
         still_marked)
  | Saves.Not_written (message, still_marked) ->
    Autosave_failed (reason_and_mark message still_marked)
  | Saves.Saved_not_marked message ->
    Autosave_failed
      ("the autosave was written, but the mark that lets a restart resume it was not, so a \
        restart may start with no machine: " ^ message)
;;

type restored_meta = {
  saved_program : string;
  saved_saves : string;
  saved_steps : int;
  saved_by : string;
  saved_ledger : entry list;  (* oldest first *)
}

(* Every field the lane wrote, or the checkpoint is corrupt: a missing step
   count is not zero and a missing ledger is not empty. *)
let meta_of_json json =
  let corrupt message = Error (Checkpoint_refused (Machine_checkpoint.Corrupt message)) in
  let field name =
    match json with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  let entry_of = function
    | `Assoc fields ->
      (match
         ( List.assoc_opt "step" fields
         , List.assoc_opt "who" fields
         , List.assoc_opt "key" fields )
       with
       | Some (`Int at_step), Some (`String who), Some (`String key_name) ->
         Some { at_step; who; key_name }
       | _ -> None)
    | _ -> None
  in
  match field "program", field "saves", field "steps", field "ledger", field "saved_by" with
  | ( Some (`String program)
    , Some (`String saves)
    , Some (`Int steps)
    , Some (`List items)
    , Some (`String saved_by) ) ->
    let ledger = List.filter_map entry_of items in
    let rec ordered previous = function
      | [] -> true
      | e :: rest -> e.at_step >= previous && e.at_step <= steps && ordered e.at_step rest
    in
    if List.length ledger <> List.length items then corrupt "a ledger line does not read"
    else if not (ordered 0 ledger) then corrupt "the ledger does not fit the saved step count"
    else if escapes saves || String.equal saves "" then corrupt "the saves name is a path"
    else Ok { saved_program = program; saved_saves = saves; saved_steps = steps; saved_by; saved_ledger = ledger }
  | _ -> corrupt "the lane's fields are missing"
;;

let snapshot_error_to_checkpoint_error = function
  | Dos_snapshot.Wrong_format { saved; supported } ->
    Machine_checkpoint.Other_format { saved; expected = supported }
  | (Dos_snapshot.Not_a_snapshot | Dos_snapshot.Corrupt _) as e ->
    Machine_checkpoint.Corrupt (Dos_snapshot.error_to_string e)
;;

let check_snapshot_header machine_bytes =
  match Dos_snapshot.header machine_bytes with
  | Error e -> Error (snapshot_error_to_checkpoint_error e)
  | Ok { Dos_snapshot.format; core = _ } ->
    if format <> Dos_snapshot.format_version then
      Error
        (Machine_checkpoint.Other_format
           { saved = format; expected = Dos_snapshot.format_version })
    else Ok ()
;;

(* Read only, through {!Machine_checkpoint}'s header, meta and {!Dos_snapshot.header}
   -- never {!Dos_snapshot.restore}, which would reconstruct the whole guest
   machine just to say who last saved it. The snapshot header and [meta_of_json]
   use the same format and metadata schema checks as restore. This lookup does
   not validate payload checksums, decoding, or guest consistency. A file that
   is there but will not read
   is its own answer: reporting it as "nothing there" would hide it until the
   next run replaced it. *)
let lookup_slot ~dir slot =
  match
    Machine_checkpoint.read ~dir slot ~machine:Machine_checkpoint.Dos
      ~format:checkpoint_format
  with
  | Error (Machine_checkpoint.No_slot _) -> No_autosave
  | Error
      ((Machine_checkpoint.Unreadable _
       | Machine_checkpoint.Other_machine _
       | Machine_checkpoint.Other_format _
       | Machine_checkpoint.Corrupt _) as e) ->
    Autosave_unreadable (Machine_checkpoint.error_to_string e)
  | Ok { Machine_checkpoint.meta; machine_bytes; header = _ } ->
    (match Unix.stat (Machine_checkpoint.path ~dir slot) with
     | exception Unix.Unix_error (e, _, _) ->
       Autosave_unreadable (Unix.error_message e)
     | st ->
       (match check_snapshot_header machine_bytes with
        | Error e -> Autosave_unreadable (Machine_checkpoint.error_to_string e)
        | Ok () ->
          (match meta_of_json meta with
           | Error e -> Autosave_unreadable (error_to_string e)
           | Ok m ->
             Autosave
               { program = m.saved_program
               ; steps = m.saved_steps
               ; saved_by = m.saved_by
               ; mtime = st.Unix.st_mtime
               })))
;;

let lookup_autosave ~dir = lookup_slot ~dir autosave_slot
;;

let lookup_previous_autosave ~dir = lookup_slot ~dir autosave_prev_slot
;;

(* Every call that ran the guest ends here. The guest has moved whatever the
   disk did, so the observation always comes back; a save that did not reach
   disk rides along in [unsaved] instead of turning the call into an error a
   caller would answer by sending the same keys again. The autosave is written
   after the game's own saves, and the record is built from named results so
   the order is not left to the compiler. *)
let ran_then_kept st ~who ran =
  let unsaved = keep_writes st in
  let autosave = autosave_after st ~who in
  Ok (observe st, { ran with unsaved; autosave })
;;

(* The saves over inventory, matched the way DOS matches names. Preparation
   snapshots the lane counter first; commit rejects a concurrent guest run. *)
let with_saves ~saves_dir files =
  match
    if Fs_compat.is_directory saves_dir then
      Sys.readdir saves_dir
      |> Array.to_list
      |> List.filter (fun f -> not (escapes f))
      |> List.filter (fun f -> not (Sys.is_directory (Filename.concat saves_dir f)))
      |> List.map (fun f ->
        (f, In_channel.with_open_bin (Filename.concat saves_dir f) In_channel.input_all))
    else []
  with
  | exception Sys_error message -> Error (Unreadable message)
  | saved ->
    let folded (name, _) = String.uppercase_ascii name in
    let inventory_only =
      List.filter (fun f -> not (List.exists (fun s -> folded s = folded f) saved)) files
    in
    Ok (inventory_only @ saved)
;;

(* ---------- lifecycle ---------- *)

(* DOS folds filenames to upper case, so DATA.DAT and data.dat are one name to
   the guest: mounting both leaves one shadowing the other while the
   observation still lists two, and the program reads bytes the inventory does
   not appear to hold. A host that keeps them apart is not a reason to guess
   which one the program meant. *)
let dos_name_collision files =
  let rec go seen = function
    | [] -> None
    | (name, _) :: rest ->
      let folded = String.uppercase_ascii name in
      (match List.assoc_opt folded seen with
       | Some earlier -> Some (earlier, name)
       | None -> go ((folded, name) :: seen) rest)
  in
  go [] files
;;

(* DOS takes both "MZ" and "ZM" as an EXE signature, and so does the core's
   loader. The signature only chooses which loader gets the image; the core
   decides whether it can place it. *)
let has_exe_signature image =
  String.length image >= 2
  && ((Char.equal image.[0] 'M' && Char.equal image.[1] 'Z')
      || (Char.equal image.[0] 'Z' && Char.equal image.[1] 'M'))
;;

(* ---------- program images ---------- *)

(* The core's EXE loader raises [Invalid_argument] on an image it cannot
   place: a header shorter than its fixed part, a module that ends inside its
   header, a file a page or more short of its module, a relocation table past
   the file. An exception out of [prepare_load] reaches the caller as a crash,
   not as the caller's mistake. [image_of_bytes] asks the core first
   ([Dos_machine.exe_payload_bytes]) and returns the image as a value only
   when the loader can take it. The header rules live in the core alone.

   Two refusals are stricter than the loader, on purpose:

   - A COM image of more than [max_com_bytes]. [load_com] copies any size up
     to the end of memory, but it then writes the 2-byte return word at
     PSP:FFFE, which lies inside such an image, and points SP there. The
     program is placed with its tail overwritten and its stack on top of it.
     DOS itself refuses a COM that does not fit its segment.
   - An EXE module of more than [max_exe_payload_bytes]. [load_exe] places it
     without complaint: addresses run modulo 1MB, so the bytes past the end of
     memory land on address 0 and overwrite the interrupt vector table.

   test_dos_lane_image runs the real loader beside the check and shows both
   facts with the loader itself, so a pin bump that moves either turns it
   red. *)

(* The machine's address space: 20 address lines. *)
let memory_bytes = 0x100000
let last_address = memory_bytes - 1

(* Both loaders put the image no lower than segment 0x1000 plus the 256-byte
   PSP. *)
let image_floor = 0x10100

(* The image starts at PSP:0100 and the return word sits at PSP:FFFE, so the
   largest image that leaves the word outside it ends at offset 0xFEFE: 65,278
   bytes. *)
let max_com_bytes = 0xFFFE - 0x100

let max_exe_payload_bytes = memory_bytes - image_floor

type image =
  | Com of string
  | Exe of string

let image_of_bytes ~program_name image =
  let refuse fmt = Printf.ksprintf (fun message -> Error (Invalid_request message)) fmt in
  let size = String.length image in
  if size = 0 then refuse "%s is empty" program_name
  else if not (has_exe_signature image) then
    if size > max_com_bytes then
      refuse "%s is %d bytes, more than a COM image holds (%d)" program_name size max_com_bytes
    else Ok (Com image)
  else
    match Dos_machine.exe_payload_bytes image with
    | Error reason -> refuse "%s is an MZ executable the core cannot load: %s" program_name reason
    | Ok payload when payload > max_exe_payload_bytes ->
      refuse "%s holds %d bytes of program, more than fit in memory (%d)" program_name payload
        max_exe_payload_bytes
    | Ok _ -> Ok (Exe image)
;;

let load_image machine = function
  | Com image -> Dos_machine.load_com machine image
  | Exe image -> Dos_machine.load_exe machine image
;;

type prepared_load = {
  load_machine : (Dos_machine.t * (string, string) Hashtbl.t * recorder) option ref;
  load_program : string;
  load_ledger_dir : string;
  load_saves_dir : string;
  load_checkpoint_dir : string;
  load_change_count : int;
}

(* What a slot holds now. An unreadable file counts as there: the campaign it
   held may be the only copy. *)
let held_in ~dir slot () =
  match lookup_slot ~dir slot with
  | No_autosave -> None
  | Autosave status -> Some (Held status)
  | Autosave_unreadable reason -> Some (Held_unreadable reason)
;;

let unless_discarding = function
  | None -> Ok ()
  | Some discard -> Error (Would_discard_previous_autosave discard)
;;

(* Puts the program's files in the machine, one by one. The core reads each
   name the way DOS does: upper-cased and cut to 8.3, a directory made for
   every [\\] or [/]. Two names can reach one file that way ("LONGFILENAME.TXT"
   and "LONGFILE.TXT"), and the second would replace the first without a word.
   [read_mounted] reads a name through the same rule as [mount_file], so a name
   that is already there is refused. *)
let mount_files machine files =
  List.fold_left
    (fun mounted (name, contents) ->
      let* () = mounted in
      match Dos_machine.read_mounted machine name with
      | Some _ ->
          Error (Invalid_request (Printf.sprintf
            "%s is the same file to DOS as an earlier one; the guest can only see one" name))
      | None ->
          (match Dos_machine.mount_file machine name contents with
           | Ok () -> Ok ()
           | Error reason ->
               Error (Invalid_request (Printf.sprintf "%s cannot be a file on the DOS drive: %s" name reason))))
    (Ok ()) files
;;

(* What the machine holds under the names it reports. [keep_writes] compares a
   file against this by the name [Dos_machine.mounted_names] gives, which is
   the name after DOS has read it, so the table is built from the machine and
   not from the names the caller passed. *)
let kept_of_mounted machine =
  let kept = Hashtbl.create 16 in
  List.iter
    (fun name -> Option.iter (Hashtbl.replace kept name) (Dos_machine.read_mounted machine name))
    (Dos_machine.mounted_names machine);
  kept
;;

let prepare_load ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave ~program_name ~program_bytes ~files =
  let* () = require_activity () in
  (* Guest writes raise this counter. A load must not install a save overlay
     read across a concurrent run of the old machine. *)
  let load_change_count = locked (fun () -> !change_count) in
  let* image = image_of_bytes ~program_name program_bytes in
  let* files = with_saves ~saves_dir files in
  match dos_name_collision files with
  | Some (earlier, later) ->
      Error (Invalid_request (Printf.sprintf
        "%s and %s are one name to DOS; the guest can only see one" earlier later))
  | None ->
      let* () =
        unless_discarding
          (Saves.would_lose previous_autosave
             (held_in ~dir:checkpoint_dir autosave_prev_slot)
             (held_in ~dir:checkpoint_dir autosave_slot))
      in
      let m = Dos_machine.create () in
      let sound = attach_observers m in
      let* () = mount_files m files in
      load_image m image;
      let kept = kept_of_mounted m in
      Ok {load_machine=ref (Some (m, kept, sound)); load_program=program_name;
          load_ledger_dir=ledger_dir; load_saves_dir=saves_dir;
          load_checkpoint_dir=checkpoint_dir; load_change_count}
;;

let commit_load ~who prepared ~announce =
  locked (fun () ->
    let* () = require_activity () in
    let* () = match !state with None -> Ok () | Some st -> refuse_other st ~who in
    if !change_count <> prepared.load_change_count then
      Error (Invalid_request "DOS machine changed during load preparation; request the load again")
    else match !(prepared.load_machine) with
    | None -> Error (Invalid_request "DOS load preparation was already consumed")
    | Some (m, kept, sound) ->
      match leave ~dir:prepared.load_checkpoint_dir Saves.leave with
      | Some message -> Error (refused_for_mark ~nothing_was:"loaded" message)
      | None ->
      prepared.load_machine := None;
      let ledger_path = Filename.concat prepared.load_ledger_dir "ledger.jsonl" in
      match
        Fs_compat.mkdir_p prepared.load_ledger_dir;
        Out_channel.with_open_bin ledger_path (fun _ -> ())
      with
      | exception Sys_error message -> Error (Unreadable message)
      | exception Unix.Unix_error (error, operation, path) ->
        Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
      | exception (Eio.Io _ as exn) ->
        Error (Unreadable (Printexc.to_string exn))
      | () ->
        let st = {m; steps=0; program=prepared.load_program; ledger_path; entries=[];
          saves_dir=prepared.load_saves_dir; checkpoint_dir=prepared.load_checkpoint_dir; kept;
          controller=pad_after_install ~who; incarnation=Random_id.uuid_v7 ();
          notes=Saves.first_notes None; sound} in
        state := Some st;
        mark_change ();
        note_activity ~who (Printf.sprintf "load %s" prepared.load_program);
        (* From here the machine is installed and the loader holds it, so
           whatever the boot does, the answer is [Ok] with how it ended and
           [announce] runs once: a result that said "nothing was loaded"
           would be false, and a skipped announce would hide a machine that
           changed. The core can raise out of a run (a malformed EXEC child);
           that is a boot fault too. Cancellation is not a fault. *)
        let booted =
          match
            running st (fun () ->
              let ran = advance st ~budget:boot_steps ~stop:Next_key in
              ran_then_kept st ~who ran)
          with
          | Ok settled -> Ok settled
          | Error (Guest_fault message) -> Error (Unimplemented_instruction message)
          | Error
              (( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _
               | Unreadable _ | Held_by _ | Unsaveable _ | Checkpoint_refused _
               | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) as error) ->
            Error (Core_exception (error_to_string error))
          | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
          | exception exn -> Error (Core_exception (Printexc.to_string exn))
        in
        (match booted with
         | Error (Unimplemented_instruction _) ->
           note_activity ~who "boot faulted: unimplemented_instruction"
         | Error (Core_exception _) ->
           note_activity ~who "boot faulted: core_exception"
         | Ok _ -> ());
        announce ();
        (match booted with
         | Ok (observation, ran) -> Ok (observation, Booted ran)
         | Error fault -> Ok (observe st, Boot_faulted fault)))
;;

let load ~who ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave ~program_name ~program_bytes ~files ~announce =
  let* prepared = prepare_load ~ledger_dir ~saves_dir ~checkpoint_dir ~previous_autosave
      ~program_name ~program_bytes ~files in
  commit_load ~who prepared ~announce
;;

let eject ~who ~announce () =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st ->
      (match refuse_other st ~who with
       | Error e -> Error e
       | Ok () ->
         (* An ejected machine stays restorable from its autosave, but a
            restart does not bring it back. *)
         (match leave ~dir:st.checkpoint_dir Saves.leave with
          | Some message -> Error (refused_for_mark ~nothing_was:"ejected" message)
          | None ->
            state := None;
            mark_change ();
            note_activity ~who "eject";
            announce ();
            Ok ())))
;;

let pass ~who ~to_ ~announce =
  let* () = match to_ with None -> Ok () | Some _ -> require_activity () in
  with_machine (fun st ->
    match refuse_other st ~who with
    | Error e -> Error e
    | Ok () ->
      let ask : Pad.ask = match to_ with Some name -> Hand_to name | None -> Free_the_pad in
      st.controller <- Pad.after_call st.controller who ask Ran;
      note_activity ~who
        (match to_ with Some name -> "pass -> " ^ name | None -> "release control");
      announce ();
      Ok (observe st))
;;

(* A holder that can no longer act cannot pass. The caller, which can read
   Keeper state (this module cannot), names the holder it found gone; the
   controller is freed only if that holder still has it, so a hand-off that
   landed in between is kept. *)
let release_left ~holder ~announce =
  with_machine (fun st ->
    if Pad.holds st.controller holder then begin
      st.controller <- None;
      note_activity ~who:holder "released (idle)";
      announce ();
      Ok true
    end
    else Ok false)
;;

let check_key_name name = Result.map (fun (_ : int) -> ()) (Dos_machine.key_of_string name)

let screen () = with_machine (fun st -> Ok (observe st))

type frame = { width : int; height : int; rgb : string }

let capture () =
  with_machine (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    Ok (observe st, { width; height; rgb = Dos_machine.frame_rgb st.m }))
;;

type identified_capture = {
  incarnation : string;
  observation : observation;
  frame : frame;
  input_count : int;
  input_ledger : entry list;
}

let capture_with_identity () =
  with_machine (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    Ok
      { incarnation = st.incarnation
      ; observation = observe st
      ; frame = { width; height; rgb = Dos_machine.frame_rgb st.m }
      ; input_count = List.length st.entries
      ; input_ledger = st.entries
      })
;;

type live =
  | Nothing_loaded
  | Unchanged of change_mark
  | Changed of change_mark * frame

(* Compare and copy under one lock hold, so the count, the incarnation and the
   pixels always describe the same machine state. An unchanged answer renders
   nothing. *)
let live ~since =
  locked (fun () ->
    match !state with
    | None -> Nothing_loaded
    | Some st ->
      let mark = { count = !change_count; incarnation = st.incarnation } in
      (match since with
       | Some seen when seen.count = mark.count
                        && String.equal seen.incarnation mark.incarnation -> Unchanged mark
       | Some _ | None ->
         let width, height = Dos_machine.frame_dims st.m in
         Changed (mark, { width; height; rgb = Dos_machine.frame_rgb st.m })))
;;

(* An observation: the mark, the pixels and the sound of the same machine
   state, under one lock hold. Reading seals the samples waiting since the
   last observation into the mark's clip. *)
let live_with_sound () =
  locked (fun () ->
    match !state with
    | None -> None
    | Some st ->
      let mark = { count = !change_count; incarnation = st.incarnation } in
      let width, height = Dos_machine.frame_dims st.m in
      Some (mark, { width; height; rgb = Dos_machine.frame_rgb st.m }, seal_sound st ~count:mark.count))
;;

let sound_samples clip = Machine_pcm.samples clip.pcm

let sound_wav clip =
  Machine_pcm.wav ~header:Dos_audio.wav_header ~rate:clip.rate clip.pcm
;;

let step ~who ~steps ~until_ready =
  with_control ~who (fun st ->
    match clamp_steps steps with
    | Error e -> Error e
    | Ok budget ->
      let ran = advance st ~budget ~stop:(if until_ready then At_rest else Budget_spent) in
      note_activity ~who (Printf.sprintf "step %d" ran.steps_run);
      ran_then_kept st ~who ran)
;;

(* ---------- input ---------- *)

let resolve_keys names =
  List.fold_left
    (fun acc name ->
      match acc with
      | Error _ -> acc
      | Ok resolved ->
        (match Dos_machine.key_of_string name with
         | Ok word -> Ok ((name, word) :: resolved)
         | Error message -> Error (Invalid_request message)))
    (Ok [])
    names
  |> Result.map List.rev
;;

(* A sequence spends one ceiling, not one per key. [budget] is what a single
   key may take -- a menu that repaints slowly needs room -- but the call as a
   whole stops at [max_steps_per_call], the same ceiling one masc_dos_step
   runs under. Per-key budgets multiply: sixty-four keys at four million each
   is a quarter of a billion machine steps held under the machine's mutex,
   with every other keeper queued behind it. A sequence that runs out comes
   back with [keys_pressed] below what was asked, and the caller sends the
   rest; the keys not pressed are not in the ledger and never reached the
   ring. *)
let press_resolved st ~who ~keys ~budget ~until_ready =
  let total = ref 0 and requests = ref 0 and pressed = ref 0 in
  let instructions = ref 0 and cycles = ref 0 in
  let last_settled = ref false in
  let last = List.length keys - 1 in
  List.iteri
    (fun i (name, word) ->
      let left = max_steps_per_call - !total in
      (* The default mode sends the next key once the guest asks for one over
         an unchanged screen. After the last key the caller reads the screen,
         so that run waits for rest; waiting for it between keys too would
         spend the call's ceiling on about five keys. Full-allowance mode
         deliberately sends one key: it does not infer permission to inject
         the remaining suffix from keyboard polling. *)
      let stop =
        if not until_ready then Budget_spent else if i < last then Next_key else At_rest
      in
      let ready = !pressed = 0 || (until_ready && !last_settled) in
      if left > 0 && ready then begin
        append_entry st { at_step = st.steps; who; key_name = name };
        Dos_machine.push_key st.m word;
        let ran = advance st ~budget:(min budget left) ~stop in
        total := !total + ran.steps_run;
        instructions := !instructions + ran.instructions_run;
        cycles := !cycles + ran.elapsed_cycles;
        requests := !requests + ran.input_requests;
        last_settled := ran.settled;
        incr pressed
      end)
    keys;
  { steps_run = !total
  ; instructions_run = !instructions
  ; elapsed_cycles = !cycles
  (* A key between others settles on less than rest: the call has only when
     its last key went in. *)
  ; settled = !last_settled && !pressed = last + 1
  ; input_requests = !requests
  ; keys_pressed = !pressed
  ; unsaved = []
  ; autosave = Not_attempted
  }
;;

let press_on st ~who ~keys ~steps ~until_ready =
  if keys = [] then Error (Invalid_request "keys must name at least one key")
  else if List.length keys > max_keys_per_call then
    Error
      (Invalid_request
         (Printf.sprintf "keys may name at most %d keys, got %d" max_keys_per_call
            (List.length keys)))
  else
    match clamp_steps steps with
    | Error e -> Error e
    | Ok budget ->
      (* Every name is resolved before anything is pressed: a typo must not
         leave half a sequence in the ring. *)
      (match resolve_keys keys with
       | Error e -> Error e
       | Ok resolved ->
         let ran = press_resolved st ~who ~keys:resolved ~budget ~until_ready in
         note_activity ~who ("press " ^ String.concat ","
           (List.map fst (List.take ran.keys_pressed resolved)));
         ran_then_kept st ~who ran)
;;

let press ~who ~keys ~steps ~until_ready =
  with_control ~who (fun st -> press_on st ~who ~keys ~steps ~until_ready)

let press_into ~saves_name ~who ~keys ~steps ~until_ready =
  with_control ~who (fun st ->
    let loaded = saves_name_of st in
    if String.equal loaded saves_name then press_on st ~who ~keys ~steps ~until_ready
    else Error (Other_program { expected = saves_name; loaded }))
;;

(* The mouse is state, not a queue. A key enters the ring and is gone; the
   cursor and buttons stay where they are put until someone moves them. That
   is why a click is one call doing two settings -- button down, then button
   up -- with the run split between them: a game that polls INT 33h or the
   BIOS data area reads the same press-and-release a human makes of it. The
   down half waits for ready like a key would, so a text-mode program that
   reacts and blocks costs no more than it needs; the up half always runs,
   whatever the down half saw, or the button would stay held for the next
   caller. A move ([buttons = 0]) sets the position and runs once. *)
(* The core's own mask for the mouse: bit 0 left, bit 1 right, bit 2 middle
   (Dos_machine.set_mouse). *)
let mouse_button_mask = 0b111

let click ~who ~x ~y ~buttons ~steps =
  with_control ~who (fun st ->
    let width, height = Dos_machine.frame_dims st.m in
    if x < 0 || y < 0 || x >= width || y >= height then
      Error
        (Invalid_request
           (Printf.sprintf "click must land inside the %dx%d frame, got (%d,%d)"
              width height x y))
    else if buttons land lnot mouse_button_mask <> 0 then
      Error
        (Invalid_request
           (Printf.sprintf
              "buttons is a bitmask of 1 left, 2 right and 4 middle (0 only moves), got %d"
              buttons))
    else
      match clamp_steps steps with
      | Error e -> Error e
      | Ok budget ->
        append_entry st
          { at_step = st.steps; who; key_name = Printf.sprintf "mouse(%d,%d,%d)" x y buttons };
        note_activity ~who (Printf.sprintf "click (%d,%d)" x y);
        Dos_machine.set_mouse st.m ~x ~y ~buttons;
        if buttons = 0 then begin
          let ran = advance st ~budget ~stop:At_rest in
          ran_then_kept st ~who ran
        end
        else begin
          let half = max 1 (budget / 2) in
          let down = advance st ~budget:half ~stop:Next_key in
          Dos_machine.set_mouse st.m ~x ~y ~buttons:0;
          let up = advance st ~budget:(budget - down.steps_run) ~stop:At_rest in
          ran_then_kept st ~who
            { steps_run = down.steps_run + up.steps_run
              ; instructions_run = down.instructions_run + up.instructions_run
              ; elapsed_cycles = down.elapsed_cycles + up.elapsed_cycles
              ; settled = up.settled
              ; input_requests = down.input_requests + up.input_requests
              ; keys_pressed = 0
              ; unsaved = []
              ; autosave = Not_attempted
              }
        end)
;;

let type_text ~who ~text ~steps ~until_ready =
  with_control ~who (fun st ->
    if String.length text = 0 then Error (Invalid_request "text must not be empty")
    else if String.length text > max_text_length then
      Error
        (Invalid_request
           (Printf.sprintf "text may be at most %d characters, got %d" max_text_length
              (String.length text)))
    else
      match clamp_steps steps with
      | Error e -> Error e
      | Ok budget ->
        let names = List.init (String.length text) (fun i -> String.make 1 text.[i]) in
        (match resolve_keys names with
         | Error e -> Error e
         | Ok resolved ->
           let ran = press_resolved st ~who ~keys:resolved ~budget ~until_ready in
           note_activity ~who (Printf.sprintf "type %d chars" ran.keys_pressed);
           ran_then_kept st ~who ran))
;;

(* ---------- checkpoints ---------- *)

let save ~who ~dir ~slot ~cap =
  with_machine (fun st ->
    (* Read under the lock, so what is reported replaced is what the write
       replaces and not what was there a moment before. *)
    let replaced =
      match lookup_slot ~dir slot with
      | No_autosave -> Fresh_slot
      | Autosave status -> Replaced status
      | Autosave_unreadable reason -> Replaced_unreadable reason
    in
    let room =
      match replaced with
      | Replaced _ | Replaced_unreadable _ -> Ok ()
      | Fresh_slot ->
        (match
           Machine_checkpoint.room cap ~dir ~suffix:Machine_checkpoint.extension
             ~counted:(fun slot -> Option.is_some (Saves.callers_own (classify_slot slot)))
         with
         | Ok () -> Ok ()
         | Error no_room -> Error (No_room no_room))
    in
    let* () = room in
    match write_checkpoint st ~who ~dir ~slot with
    | Ok () ->
      note_activity ~who ("save " ^ Machine_checkpoint.slot_to_string slot);
      Ok (observe st, replaced)
    | Error e -> Error e)
;;

type deleted =
  | Deleted of autosave_status
  | Deleted_unreadable of string

let delete ~who ~dir ~slot =
  locked (fun () ->
    (* Read under the lock, so what is reported deleted is what the unlink
       removes. *)
    let held =
      match lookup_slot ~dir slot with
      | No_autosave -> None
      | Autosave status -> Some (Deleted status)
      | Autosave_unreadable reason -> Some (Deleted_unreadable reason)
    in
    match held with
    | None -> Error (Machine_checkpoint.Nothing_saved slot)
    | Some deleted ->
      let* () = Machine_checkpoint.remove ~dir ~suffix:Machine_checkpoint.extension slot in
      note_activity ~who ("delete " ^ Machine_checkpoint.slot_to_string slot);
      Ok deleted)
;;

type restore_payload = {
  restore_machine : Dos_machine.t;
  restore_sound : recorder;
  restore_kept : (string, string) Hashtbl.t;
  restore_meta : restored_meta;
  restore_entries : entry list;
  restore_staged_ledger : string;
  restore_ledger_path : string;
  restore_saves_dir : string;
  restore_checkpoint_dir : string;
  restore_slot : named_slot Saves.slot;
      (* Classified once by [prepare_restore]; its file is [checkpoint_slot]. *)
  restore_consent : previous_autosave_consent;
  restore_slot_writes : int;
  restore_previous_writes : int;
      (* How many times this lane replaced the previous autosave when the
         consent was checked. A load that lands between preparation and commit
         copies the autosave into that slot, and the restore's own first
         autosave would then discard what it just kept. *)
}

type prepared_restore = restore_payload option Atomic.t

let remove_restore_stage path =
  try Unix.unlink path with Unix.Unix_error (Unix.ENOENT,_,_) -> ()

let discard_prepared_restore prepared =
  match Atomic.exchange prepared None with
  | None -> ()
  | Some owned -> remove_restore_stage owned.restore_staged_ledger
;;

let prepare_restore ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of =
  let classified = classify_slot slot in
  let slot = checkpoint_slot classified in
  let* () = require_activity () in
  let restore_slot_writes, restore_previous_writes =
    locked (fun () ->
      ( checkpoint_write_count (Machine_checkpoint.path ~dir slot)
      , checkpoint_write_count (Machine_checkpoint.path ~dir autosave_prev_slot) )) in
  let* () =
    unless_discarding
      (Saves.restore_would_lose classified
         (fun () -> Sys.file_exists (Machine_checkpoint.path ~dir slot))
         previous_autosave (held_in ~dir autosave_prev_slot) (held_in ~dir autosave_slot))
  in
  let* checkpoint = match Machine_checkpoint.read ~dir slot ~machine:Machine_checkpoint.Dos
      ~format:checkpoint_format with
    | Ok checkpoint -> Ok checkpoint
    | Error (Machine_checkpoint.Unreadable message) -> Error (Unreadable message)
    | Error
        ((Machine_checkpoint.No_slot _
         | Machine_checkpoint.Other_machine _
         | Machine_checkpoint.Other_format _
         | Machine_checkpoint.Corrupt _) as e) -> Error (Checkpoint_refused e) in
  let* meta = meta_of_json checkpoint.Machine_checkpoint.meta in
  let* m, sound = match Dos_snapshot.restore checkpoint.machine_bytes with
    | Ok m -> Ok (m, attach_observers m)
    | Error e -> Error (Checkpoint_refused (snapshot_error_to_checkpoint_error e)) in
  let kept = kept_of_mounted m in
  let lines = String.concat ""
      (List.map (fun e -> Yojson.Safe.to_string (entry_json e) ^ "\n") meta.saved_ledger) in
  let entries = List.rev meta.saved_ledger in
  let saves_dir = saves_dir_of meta.saved_saves in
  try
    Fs_compat.mkdir_p ledger_dir;
    let temporary,channel = Filename.open_temp_file ~temp_dir:ledger_dir ".restore-ledger-" ".tmp" in
    let transferred = ref false in
    Fun.protect ~finally:(fun () ->
      close_out_noerr channel;
      if not !transferred then remove_restore_stage temporary)
      (fun () ->
        output_string channel lines;
        close_out channel;
        let prepared = Atomic.make (Some {
          restore_machine=m;restore_sound=sound;restore_kept=kept;restore_meta=meta;restore_entries=entries;
          restore_staged_ledger=temporary;restore_ledger_path=Filename.concat ledger_dir "ledger.jsonl";
          restore_saves_dir=saves_dir;restore_checkpoint_dir=dir;restore_slot=classified;
          restore_consent=previous_autosave;
          restore_slot_writes;restore_previous_writes}) in
        transferred := true;
        Ok prepared)
  with
  | Sys_error message -> Error (Unreadable message)
  | Unix.Unix_error (error,operation,path) ->
      Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
  | Eio.Io _ as exn ->
      Error (Unreadable (Printexc.to_string exn))
;;

(* The commit itself, under the lock, once the caller's activity and admission
   checks passed. [controller] holds the restored machine: the caller who asked
   for it, or nobody for a worker's start. [by] names who did it on the
   activity feed. The caller's cleanup and this commit atomically compete for
   the one payload; cleanup can never unlink a staged file already owned here. *)
let commit_admitted ~controller ~by prepared ~announce =
  match Atomic.exchange prepared None with
  | None -> Error (Invalid_request "DOS restore preparation was already consumed or discarded")
  | Some owned ->
    Fun.protect ~finally:(fun () -> remove_restore_stage owned.restore_staged_ledger)
      (fun () ->
        let slot = checkpoint_slot owned.restore_slot in
        let dir = owned.restore_checkpoint_dir in
        let unchanged slot writes =
          checkpoint_write_count (Machine_checkpoint.path ~dir slot) = writes
        in
        match
          Saves.restore_objection owned.restore_slot
            (unchanged slot owned.restore_slot_writes)
            (unchanged autosave_prev_slot owned.restore_previous_writes)
            owned.restore_consent (held_in ~dir autosave_prev_slot) (held_in ~dir autosave_slot)
        with
        | Some Saves.Slot_saved_again ->
          Error (Invalid_request (Printf.sprintf
            "DOS checkpoint %s was saved again during restore preparation; request the restore again"
            (Machine_checkpoint.slot_to_string slot)))
        | Some Saves.Previous_replaced ->
          Error (Invalid_request
            "the previous autosave changed during restore preparation; request the restore again")
        | Some (Saves.Would_discard discard) -> Error (Would_discard_previous_autosave discard)
        | None ->
        let meta = owned.restore_meta in
        let st = {m=owned.restore_machine; steps=meta.saved_steps; program=meta.saved_program;
          ledger_path=owned.restore_ledger_path; entries=owned.restore_entries;
          saves_dir=owned.restore_saves_dir;checkpoint_dir=owned.restore_checkpoint_dir;
          kept=owned.restore_kept;controller;
          incarnation=Random_id.uuid_v7 ();
          notes=Saves.first_notes (Some owned.restore_slot); sound=owned.restore_sound} in
        (* Read before anything changes: the core's readers can raise, and a
           machine must not be published, nor the mark removed, for a commit
           that then fails. *)
        let observation = observe st in
        match leave ~dir (fun notes -> Saves.before_restore notes owned.restore_slot) with
        | Some message -> Error (refused_for_mark ~nothing_was:"restored" message)
        | None ->
        (* The checkpoint's ledger replaces the file. At a worker's start this
           drops any keys a killed process appended after its last autosave;
           what those keys did to the guest died with that process too, so the
           ledger and the machine still agree. *)
        match Sys.rename owned.restore_staged_ledger owned.restore_ledger_path with
        | exception Sys_error message -> Error (Unreadable message)
        | () ->
          state := Some st;
          mark_change ();
          note_activity ~who:by ("restore " ^ Machine_checkpoint.slot_to_string slot);
          announce ();
          Ok observation)
;;

let commit_restore ~who prepared ~announce =
  (* After admission the lock covers revalidation and publication only. *)
  locked (fun () ->
    let* () = require_activity () in
    let* () = match !state with None -> Ok () | Some st -> refuse_other st ~who in
    commit_admitted ~controller:(pad_after_install ~who) ~by:who prepared ~announce)
;;

let restore ~who ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of ~announce =
  let* prepared = prepare_restore ~dir ~slot ~previous_autosave ~ledger_dir ~saves_dir_of in
  Fun.protect ~finally:(fun () -> discard_prepared_restore prepared)
    (fun () -> commit_restore ~who prepared ~announce)
;;

type resume =
  | Nothing_to_resume
  | Machine_loaded
  | Resumed of observation
  | Not_resumed of error
  | Resume_raised of string

(* Who did it, on the activity feed: nobody asked for this machine, and no
   Keeper's name is put on what a worker does as it starts. *)
let worker_start = "worker start"

(* The restore of the autosave a caller would make, admitted only with no
   machine loaded: nobody asked, so nobody's machine is replaced. The checks
   run in this order: a loaded machine, then the resume mark, then the file,
   and only then activity and the file's contents, so a loaded machine wins
   over everything and a missing mark or file is always a quiet
   [Nothing_to_resume]. The consent argument is never consulted for this slot
   ([Saves.restore_would_lose]). The restore runs inside the worker before it
   serves, so an exception from it is reported as [Resume_raised] and never
   ends the worker; cancellation goes on unwinding. *)
let resume_autosave ~dir ~ledger_dir ~saves_dir_of =
  let found () =
    Saves.at_start (Option.is_some !state)
      (fun () -> Sys.file_exists (resume_mark_path ~dir))
      (fun () -> Sys.file_exists (Machine_checkpoint.path ~dir autosave_slot))
  in
  let attempt () =
    match locked found with
    | Saves.Already_running -> Machine_loaded
    | Saves.Nothing_to_resume -> Nothing_to_resume
    | Saves.Resume_autosave ->
      (match
        prepare_restore ~dir ~slot:autosave_slot ~previous_autosave:Keep_previous_autosave
          ~ledger_dir ~saves_dir_of
      with
      | Error (Checkpoint_refused (Machine_checkpoint.No_slot _)) -> Nothing_to_resume
      | Error
          (( Activity_disabled | Activity_unobserved | No_machine | Invalid_request _
           | Unreadable _ | Held_by _ | Guest_fault _ | Unsaveable _
           | Checkpoint_refused
               ( Machine_checkpoint.Unreadable _ | Machine_checkpoint.Other_machine _
               | Machine_checkpoint.Other_format _ | Machine_checkpoint.Corrupt _ )
           | Other_program _ | Would_discard_previous_autosave _ | No_room _ ) as error) ->
        Not_resumed error
      | Ok prepared ->
        Fun.protect ~finally:(fun () -> discard_prepared_restore prepared) (fun () ->
          locked (fun () ->
            match require_activity () with
            | Error error -> Not_resumed error
            | Ok () ->
              (match found () with
               | Saves.Already_running -> Machine_loaded
               | Saves.Nothing_to_resume -> Nothing_to_resume
               | Saves.Resume_autosave ->
                 (match
                    commit_admitted ~controller:None ~by:worker_start prepared ~announce:ignore
                  with
                  | Ok observation -> Resumed observation
                  | Error error -> Not_resumed error)))))
  in
  let resumed =
    match attempt () with
    | resumed -> resumed
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> Resume_raised (Printexc.to_string exn)
  in
  let failed reason =
    locked (fun () ->
      note_activity ~who:worker_start
        ("restore " ^ Machine_checkpoint.slot_to_string autosave_slot ^ " failed: " ^ reason))
  in
  (match resumed with
   | Not_resumed error -> failed (error_to_string error)
   | Resume_raised exn -> failed ("the restore raised " ^ exn)
   | Nothing_to_resume | Machine_loaded | Resumed _ -> ());
  resumed
;;

let checkpoints listing ~dir =
  match Machine_checkpoint.list listing ~dir with
  | Ok page -> Ok page
  | Error message -> Error (Unreadable message)
;;

(* ---------- introspection ---------- *)

(* An address the machine has: 0 to [last_address]. The only way to make one
   is [address_of_int], so [peek] cannot be handed a sentinel. *)
type address = int

let address_of_int n =
  if n < 0 || n > last_address then
    Error (Invalid_request (Printf.sprintf "address must be 0..0x%X, got %d" last_address n))
  else Ok n
;;

let address_to_int address = address

let peek ~address ~length =
  with_machine (fun st ->
    if length < 1 || length > peek_max_bytes then
      Error
        (Invalid_request
           (Printf.sprintf "length must be 1..%d, got %d" peek_max_bytes length))
    else begin
      let b = Buffer.create (length * 2) in
      for i = 0 to length - 1 do
        Buffer.add_string b
          (Printf.sprintf "%02x" (Dos_machine.mem_read st.m ((address + i) land last_address)))
      done;
      Ok (Buffer.contents b)
    end)
;;

let ledger () =
  locked (fun () ->
    match !state with
    | None -> []
    | Some st -> List.rev st.entries)
;;

end

(* ---- one side ---- *)

let program name =
  match name with
  | "hello" -> "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$" (* a key ends it *)
  | "echo" -> "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\x88\xc2\xb4\x02\xcd\x21\xeb\xf0" (* goes on for ever *)
  | "fault" -> "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\x0f\x05" (* a key breaks it *)
  | _ -> "\x0f\x05" (* breaks at once *)

type call =
  | Load of string * string * bool
  | Restore of string * string * bool
  | Prepare of string * bool
  | Commit of string
  | Press of string * string
  | Step of string
  | Save of string * string
  | Delete of string * string
  | Pass of string * string option
  | Eject of string
  | Lose_the_autosave (* somebody removes the file by hand *)
  | Restart

let say_call = function
  | Load (who, p, c) -> Printf.sprintf "%s loads %s%s" who p (if c then " and agrees" else "")
  | Restore (who, s, c) -> Printf.sprintf "%s restores %s%s" who s (if c then " and agrees" else "")
  | Prepare (s, c) -> Printf.sprintf "prepare %s%s" s (if c then " and agree" else "")
  | Commit who -> who ^ " commits" | Press (who, k) -> who ^ " presses " ^ k | Step who -> who ^ " steps"
  | Save (who, s) -> who ^ " saves " ^ s | Delete (who, s) -> who ^ " deletes " ^ s
  | Pass (who, to_) -> who ^ " passes to " ^ Option.value to_ ~default:"nobody"
  | Eject who -> who ^ " ejects" | Restart -> "the server restarts"
  | Lose_the_autosave -> "the autosave file is removed"

let slot_of name = Result.get_ok (Machine_checkpoint.slot_of_string name)
let cap = Result.get_ok (Machine_checkpoint.slot_cap_of_int 2)


module Old_side = struct
  open Old

  let prepared : prepared_restore option ref = ref None

  let forget () =
    Option.iter discard_prepared_restore !prepared; prepared := None

  let start dir =
    forget ();
    state := None; Hashtbl.reset checkpoint_writes; change_count := 0; Atomic.set activity_feed [];
    install_activity_observer (Some (fun () -> Machine_configuration.Enabled))

  let seen (o : observation) =
    Printf.sprintf "%d steps, %s, held by %s" o.steps (Option.value o.program ~default:"no program") (Option.value o.controller ~default:"nobody")

  let ran (r : ran) =
    Printf.sprintf "%d run, settled %b, %s" r.steps_run r.settled
      (match r.autosave with Not_attempted -> "nothing to save" | Autosaved -> "saved" | Autosave_failed why -> "NOT SAVED: " ^ why)

  let status (s : autosave_status) = Printf.sprintf "%s at %d by %s" s.program s.steps s.saved_by

  let error = error_to_string
  let answered f = function Ok x -> f x | Error e -> "REFUSED: " ^ error e

  let call dir =
    let checkpoints = Filename.concat dir "checkpoints" in
    let agreed c = if c then Discard_previous_autosave else Keep_previous_autosave in
    let saves_dir_of _ = Filename.concat dir "game" in
    let named s f = match classify_slot (slot_of s) with
      | Named n -> f n | Current_autosave | Previous_autosave -> "the lane's own" in
    let both (o, r) = seen o ^ "; " ^ ran r in
    fun asked ->
      try match asked with
        | Load (who, p, c) ->
          load ~who ~ledger_dir:dir ~saves_dir:(saves_dir_of ()) ~checkpoint_dir:checkpoints ~previous_autosave:(agreed c)
            ~program_name:(p ^ ".com") ~program_bytes:(program p) ~files:[] ~announce:ignore
          |> answered (fun (o, boot) -> seen o ^ "; " ^ (match boot with
              | Booted r -> ran r | Boot_faulted (Unimplemented_instruction m) -> "faulted: " ^ m
              | Boot_faulted (Core_exception m) -> "raised: " ^ m))
        | Restore (who, s, c) ->
          restore ~who ~dir:checkpoints ~slot:(slot_of s) ~previous_autosave:(agreed c) ~ledger_dir:dir ~saves_dir_of
            ~announce:ignore |> answered seen
        | Prepare (s, c) ->
          forget ();
          prepare_restore ~dir:checkpoints ~slot:(slot_of s) ~previous_autosave:(agreed c) ~ledger_dir:dir ~saves_dir_of
          |> answered (fun p -> prepared := Some p; "prepared")
        | Commit who ->
          (match !prepared with
           | None -> "nothing prepared"
           | Some p ->
             let answer = commit_restore ~who p ~announce:ignore |> answered seen in
             forget (); answer)
        | Press (who, k) -> press ~who ~keys:[ k ] ~steps:3_000 ~until_ready:true |> answered both
        | Step who -> step ~who ~steps:700 ~until_ready:false |> answered both
        | Save (who, s) -> named s (fun slot -> save ~who ~dir:checkpoints ~slot ~cap
            |> answered (fun (o, r) -> seen o ^ (match r with Fresh_slot -> "" | Replaced s -> "; over " ^ status s
                | Replaced_unreadable w -> "; over an unreadable file " ^ w)))
        | Delete (who, s) -> named s (fun slot -> match delete ~who ~dir:checkpoints ~slot with
            | Ok (Deleted s) -> "deleted " ^ status s | Ok (Deleted_unreadable w) -> "deleted an unreadable file " ^ w
            | Error e -> Machine_checkpoint.removal_error_to_string e)
        | Pass (who, to_) -> pass ~who ~to_ ~announce:ignore |> answered seen
        | Eject who -> eject ~who ~announce:ignore () |> answered (fun () -> "ejected")
        | Lose_the_autosave ->
          (try Sys.remove (Filename.concat checkpoints "autosave.ckpt"); "removed" with Sys_error _ -> "no file")
        | Restart ->
          forget ();
          state := None; Hashtbl.reset checkpoint_writes;
          (match resume_autosave ~dir:checkpoints ~ledger_dir:dir ~saves_dir_of with
           | Nothing_to_resume -> "nothing to resume" | Machine_loaded -> "a machine is there"
           | Resumed o -> "resumed " ^ seen o | Not_resumed e -> "not resumed: " ^ error e
           | Resume_raised w -> "raised " ^ w)
      with Broken name -> "BROKE at " ^ name
end

module New_side = struct
  open New

  let prepared : prepared_restore option ref = ref None

  let forget () =
    Option.iter discard_prepared_restore !prepared; prepared := None

  let start dir =
    forget ();
    state := None; Hashtbl.reset checkpoint_writes; change_count := 0; Atomic.set activity_feed [];
    install_activity_observer (Some (fun () -> Machine_configuration.Enabled))

  let seen (o : observation) =
    Printf.sprintf "%d steps, %s, held by %s" o.steps (Option.value o.program ~default:"no program") (Option.value o.controller ~default:"nobody")

  let ran (r : ran) =
    Printf.sprintf "%d run, settled %b, %s" r.steps_run r.settled
      (match r.autosave with Not_attempted -> "nothing to save" | Autosaved -> "saved" | Autosave_failed why -> "NOT SAVED: " ^ why)

  let status (s : autosave_status) = Printf.sprintf "%s at %d by %s" s.program s.steps s.saved_by

  let error = error_to_string
  let answered f = function Ok x -> f x | Error e -> "REFUSED: " ^ error e

  let call dir =
    let checkpoints = Filename.concat dir "checkpoints" in
    let agreed c = if c then Discard_previous_autosave else Keep_previous_autosave in
    let saves_dir_of _ = Filename.concat dir "game" in
    let named s f = match classify_slot (slot_of s) with
      | Named n -> f n | Current_autosave | Previous_autosave -> "the lane's own" in
    let both (o, r) = seen o ^ "; " ^ ran r in
    fun asked ->
      try match asked with
        | Load (who, p, c) ->
          load ~who ~ledger_dir:dir ~saves_dir:(saves_dir_of ()) ~checkpoint_dir:checkpoints ~previous_autosave:(agreed c)
            ~program_name:(p ^ ".com") ~program_bytes:(program p) ~files:[] ~announce:ignore
          |> answered (fun (o, boot) -> seen o ^ "; " ^ (match boot with
              | Booted r -> ran r | Boot_faulted (Unimplemented_instruction m) -> "faulted: " ^ m
              | Boot_faulted (Core_exception m) -> "raised: " ^ m))
        | Restore (who, s, c) ->
          restore ~who ~dir:checkpoints ~slot:(slot_of s) ~previous_autosave:(agreed c) ~ledger_dir:dir ~saves_dir_of
            ~announce:ignore |> answered seen
        | Prepare (s, c) ->
          forget ();
          prepare_restore ~dir:checkpoints ~slot:(slot_of s) ~previous_autosave:(agreed c) ~ledger_dir:dir ~saves_dir_of
          |> answered (fun p -> prepared := Some p; "prepared")
        | Commit who ->
          (match !prepared with
           | None -> "nothing prepared"
           | Some p ->
             let answer = commit_restore ~who p ~announce:ignore |> answered seen in
             forget (); answer)
        | Press (who, k) -> press ~who ~keys:[ k ] ~steps:3_000 ~until_ready:true |> answered both
        | Step who -> step ~who ~steps:700 ~until_ready:false |> answered both
        | Save (who, s) -> named s (fun slot -> save ~who ~dir:checkpoints ~slot ~cap
            |> answered (fun (o, r) -> seen o ^ (match r with Fresh_slot -> "" | Replaced s -> "; over " ^ status s
                | Replaced_unreadable w -> "; over an unreadable file " ^ w)))
        | Delete (who, s) -> named s (fun slot -> match delete ~who ~dir:checkpoints ~slot with
            | Ok (Deleted s) -> "deleted " ^ status s | Ok (Deleted_unreadable w) -> "deleted an unreadable file " ^ w
            | Error e -> Machine_checkpoint.removal_error_to_string e)
        | Pass (who, to_) -> pass ~who ~to_ ~announce:ignore |> answered seen
        | Eject who -> eject ~who ~announce:ignore () |> answered (fun () -> "ejected")
        | Lose_the_autosave ->
          (try Sys.remove (Filename.concat checkpoints "autosave.ckpt"); "removed" with Sys_error _ -> "no file")
        | Restart ->
          forget ();
          state := None; Hashtbl.reset checkpoint_writes;
          (match resume_autosave ~dir:checkpoints ~ledger_dir:dir ~saves_dir_of with
           | Nothing_to_resume -> "nothing to resume" | Machine_loaded -> "a machine is there"
           | Resumed o -> "resumed " ^ seen o | Not_resumed e -> "not resumed: " ^ error e
           | Resume_raised w -> "raised " ^ w)
      with Broken name -> "BROKE at " ^ name
end

(* ---- both ---- *)

let rec remove path =
  if Sys.is_directory path
  then (Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path)
  else Sys.remove path

let files_in dir =
  let checkpoints = Filename.concat dir "checkpoints" in
  let read path = In_channel.with_open_bin path In_channel.input_all in
  let listed = if Sys.file_exists checkpoints then List.sort compare (Array.to_list (Sys.readdir checkpoints)) else [] in
  let ledger = Filename.concat dir "ledger.jsonl" in
  List.map (fun name -> name, Digest.to_hex (Digest.string (read (Filename.concat checkpoints name)))) listed
  @ [ "ledger", if Sys.file_exists ledger then read ledger else "none" ]

let replace_all ~what ~by text =
  let n = String.length what in
  let b = Buffer.create (String.length text) in
  let rec go i =
    if i >= String.length text then ()
    else if i + n <= String.length text && String.equal (String.sub text i n) what then (Buffer.add_string b by; go (i + n))
    else (Buffer.add_char b text.[i]; go (i + 1)) in
  go 0; Buffer.contents b

let table : (string, int) Hashtbl.t = Hashtbl.create 32
let count name = Hashtbl.replace table name (1 + Option.value ~default:0 (Hashtbl.find_opt table name))
let starts what text = String.length text >= String.length what && String.equal (String.sub text 0 (String.length what)) what
let contains what text =
  let n = String.length what in
  let rec at i = i + n <= String.length text && (String.equal (String.sub text i n) what || at (i + 1)) in at 0

let pick random list = List.nth list (Random.State.int random (List.length list))

let a_call random ~interleaved =
  let who = pick random [ "a"; "a"; "a"; "a"; "a"; "a"; "a"; "b" ] in
  let agrees = Random.State.int random 3 = 0 in
  let named = pick random [ "one"; "two"; "three" ] in
  let any = pick random [ "autosave"; "AUTOSAVE"; "autosave-prev"; "autosave-prev"; "one"; "one"; "one"; "one"; "two"; "missing" ] in
  match Random.State.int random (if interleaved then 28 else 22) with
  | 0 | 1 | 2 | 3 -> Load (who, pick random [ "hello"; "echo"; "echo"; "echo"; "fault"; "broken" ], agrees)
  | 4 | 5 | 6 | 7 -> Restore (who, any, agrees)
  | 8 | 9 | 10 | 11 -> Press (who, pick random [ "a"; "b" ])
  | 12 | 13 -> Step who
  | 14 | 15 -> Save (who, pick random [ named; named; "autosave" ])
  | 16 -> Delete (who, pick random [ named; "autosave-prev" ])
  | 17 -> Pass (who, pick random [ None; None; Some "b"; Some "a" ])
  | 18 | 19 -> Eject who
  | 20 | 21 -> Restart
  | 22 | 23 -> Prepare (any, agrees)
  | _ -> Commit who

let a_fate random = match Random.State.int random 6 with
  | 0 | 1 -> Works | 2 -> Fails false | 3 -> Fails true | 4 -> Raises false | _ -> Raises true

let some_luck random =
  if Random.State.int random 2 > 0 then kind
  else { copy = a_fate random; write = a_fate random; set = a_fate random; drop = a_fate random }

(* What the change is meant to alter. A history stops at its first difference. *)
let expected ~asked ~old_answer ~new_answer ~drop_failed ~set_fails ~old_files ~new_files =
  let but_the_mark files = List.filter (fun (name, _) -> not (String.equal name mark_name)) files in
  match asked with
  | Commit _ when contains "would be replaced, so nothing was done" new_answer
      && not (contains "would be replaced, so nothing was done" old_answer) ->
    Some "a commit asks again before it would discard the previous autosave"
  | _ when drop_failed && but_the_mark old_files = but_the_mark new_files
      && (String.equal old_answer new_answer || contains "the autosave was written, but the mark" new_answer
          || (set_fails && starts "BROKE" new_answer)) ->
    Some "a mark that could not be taken away is set again with the next save"
  | _ -> None

let opening random ~interleaved =
  let first = [ Load ("a", "echo", true); Press ("a", "a"); Save ("a", "one") ] in
  match Random.State.int random 4 with
  | 0 -> first
  | 1 -> first @ [ Load ("a", "echo", true); Press ("a", "b") ]
  | _ when interleaved ->
    (* Nothing to lose when it is prepared: only the previous autosave is there. *)
    first @ [ Load ("a", "hello", true); Step "a"; Lose_the_autosave; Prepare ("one", false) ]
  | _ -> first @ [ Load ("a", "hello", true); Step "a" ]

let one_history random ~root ~calls ~interleaved ~unlucky n =
  let waiting = ref (opening random ~interleaved) in
  let place side = Filename.concat root (Printf.sprintf "%s-%d" side n) in
  let old_dir = place "o" and new_dir = place "n" in
  Unix.mkdir old_dir 0o755; Unix.mkdir new_dir 0o755;
  Old_side.start old_dir; New_side.start new_dir;
  let old_call = Old_side.call old_dir and new_call = New_side.call new_dir in
  let trail = ref [] in
  let drop_failed = ref false in
  let settled dir answer = replace_all ~what:"would start with no machine" ~by:"may start with no machine"
      (replace_all ~what:dir ~by:"ROOT" answer) in
  let rec go left =
    if left > 0 then begin
      let asked, today = match !waiting with
        | first :: rest -> waiting := rest; first, kind
        | [] -> a_call random ~interleaved, (if unlucky then some_luck random else kind) in
      luck := today;
      let old_answer = settled old_dir (old_call asked) in
      let new_answer = settled new_dir (new_call asked) in
      luck := kind;
      count "CALLS COMPARED";
      if contains "could not be kept" new_answer then count "ANSWER not kept";
      if contains "could not be removed" new_answer || contains "mark that lets" new_answer then count "ANSWER about the mark";
      (match asked with Commit _ when contains "would be replaced" new_answer -> count "ANSWER a commit that asks" | _ -> ());
      if today <> kind then count "CALLS WITH A BROKEN DISK";
      let what = say_call asked in
      trail := Printf.sprintf "%s%s -> %s" what (if today = kind then "" else " (unlucky)") new_answer :: !trail;
      count ("answer: " ^ (match String.index_opt new_answer ':' with
        | Some i when starts "REFUSED" new_answer || starts "NOT" new_answer -> String.sub new_answer 0 (min (String.length new_answer) 60)
        | _ -> if contains "NOT SAVED" new_answer then "ran, not saved" else if contains "saved" new_answer then "ran and saved"
               else String.sub new_answer 0 (min 14 (String.length new_answer))));
      let old_files = files_in old_dir and new_files = files_in new_dir in
      let files_differ = old_files <> new_files in
      if String.equal old_answer new_answer && not files_differ then begin
        (match asked, today.drop with
         | (Load _ | Restore _ | Commit _), (Fails _ | Raises _) when starts "REFUSED" new_answer || starts "BROKE" new_answer -> drop_failed := true
         | _ -> ());
        go (left - 1)
      end
      else match expected ~asked ~old_answer ~new_answer ~drop_failed:!drop_failed ~set_fails:(today.set <> Works) ~old_files ~new_files with
        | Some why -> count ("EXPECTED DIFFERENCE: " ^ why)
        | None ->
          List.iter print_endline (List.rev !trail);
          Printf.printf "OLD %s\nNEW %s\n" old_answer new_answer;
          List.iter (fun (a, b) -> Printf.printf "old file %s %s\n" a b) old_files;
          List.iter (fun (a, b) -> Printf.printf "new file %s %s\n" a b) new_files;
          Alcotest.failf "history %d: the lanes parted at: %s" n what
    end in
  go calls;
  Old_side.forget (); New_side.forget ();
  remove old_dir; remove new_dir

let compared ~interleaved ~unlucky ~seconds ~seed () =
  Hashtbl.reset table;
  let base = if Sys.file_exists "/dev/shm" then "/dev/shm" else Filename.get_temp_dir_name () in
  let root = Filename.temp_dir ~temp_dir:base "dos-saves-" "" in
  let random = Random.State.make [| seed |] in
  let until = Unix.gettimeofday () +. seconds in
  let n = ref 0 in
  while Unix.gettimeofday () < until do
    incr n;
    one_history random ~root ~calls:30 ~interleaved ~unlucky !n
  done;
  remove root;
  Printf.printf "RESULT histories: %d\n" !n;
  List.iter (fun (name, n) -> Printf.printf "RESULT %s: %d\n" name n)
    (List.sort compare (List.of_seq (Hashtbl.to_seq table)))

let () =
  Alcotest.run "old and new saves"
    [ "same calls", [ Alcotest.test_case "a disk that works" `Quick (compared ~interleaved:false ~unlucky:false ~seconds:40. ~seed:1)
                    ; Alcotest.test_case "a disk that breaks" `Quick (compared ~interleaved:false ~unlucky:true ~seconds:70. ~seed:2)
                    ; Alcotest.test_case "restores prepared while others play" `Quick (compared ~interleaved:true ~unlucky:true ~seconds:70. ~seed:3) ] ]
