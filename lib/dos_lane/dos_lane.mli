(** Dos_lane — the one DOS machine the workspace plays on.

    The attached worker owns the DOS core, so its callers put keys into the
    same {!Dos_machine.t}. Time advances through explicit execution calls;
    each call is capped at {!max_steps_per_call}.

    {b Time is machine steps, not frames.} Each step executes a guest
    instruction or advances an idle wait clock. The input ledger retains
    this execution clock; run results separately count guest instructions.
    By default a call returns once the guest has polled an empty keyboard
    in {!rest_readings} screen readings since the last new screen.
    A timed transition that holds a still screen for longer looks the same.
    Neither this observation nor an instruction count proves a game's final
    prompt. [until_ready=false] executes an explicit
    machine-step allowance; callers inspect the resulting screen before
    choosing another input.

    {!press} queues individual keystrokes in the BIOS ring buffer.
    {!press_timed} keeps keys down for a specified number of guest frames.
    The worker can also release a named hold when the viewer stops renewing
    it. This cleanup advances no guest time.

    Every key is appended to a ledger as (step, who, key). The execution
    clock retains idle intervals between inputs. The guest reads the emulated
    clock advanced through execution calls, rather than the host wall clock. *)

type observation = {
  steps : int;  (** machine execution steps since load, including idle waits *)
  video_mode : int;  (** BIOS mode number: 3 is 80x25 text, 0x13 is VGA *)
  width : int;
  height : int;  (** the frame this mode would draw *)
  cs : int;
  ip : int;
  psp : int;
      (** the program's PSP segment. Only a COM image starts with [cs] equal
          to it; an EXE begins in its own code segment, so a caller reading
          the PSP through {!peek} has to be told where it is. *)
  exited : bool;  (** the program called INT 21h AH=4Ch or fell into INT 20h *)
  exit_code : int;
  halted : bool;  (** HLT — waiting for an interrupt, not finished *)
  waiting_for_key : bool;
      (** Latched observation that a keyboard read or poll found the ring
          empty. Nonblocking polls and direct BIOS ring reads also set it;
          this does not mean the guest is blocked or ready for another key. *)
  watches_keys : bool;
      (** The program has its own INT 9 and reads keys going down and up
          itself, as an action game does. {!press_timed} holds a key for it.
          False while it reads the characters the BIOS gives it. *)
  ticks : int;  (** BIOS timer ticks, 18.2/s by default *)
  screen_text : string;
      (** the 80x25 (or 40x25) text page as UTF-8, code page 437 kept — box
          drawing and game glyphs survive. Rows are newline-separated. Text
          modes only; a graphics mode leaves whatever the text page held. *)
  frame_nonblack : int;
      (** graphics-mode reading of the same frame: the number of 8x16 cells
          holding any pixel brighter than near-black. A text mode has a value
          here too — its frame is the text page rendered — so a caller can
          fingerprint either kind of screen with one field. Two different
          screens can share a count; use it to notice change, not to read. *)
  frame_ascii : string;
      (** the whole frame as a coarse luminance map: 8x16 pixel cells, each
          one character of " .:-=+*#%@", rows newline-separated. This is the
          only field that shows what a graphics mode drew. A VGA game's
          title screen, map and menus read here the way text programs read
          in [screen_text]. *)
  program : string option;  (** the loaded program's name *)
  saves_name : string option;
      (** the name the program's saves are kept under: the inventory name
          [masc_dos_load] was given, where [program] is the file it booted.
          Several games can boot the same launcher file. *)
  controller : string option;
      (** who may move this machine's time now; [None] until someone does.
          See {!pass}. *)
  files : string list;  (** file names the guest can open, sorted *)
}

type entry = { at_step : int; who : string; key_name : string }

type autosave_status = { program : string; steps : int; saved_by : string; mtime : float }
(** [mtime] is the checkpoint file's modification time: meta records who saved
    it, not when. *)

type autosave_lookup =
  | No_autosave
  | Autosave of autosave_status
  | Autosave_unreadable of string
      (** a file is there but this server will not read it, with the reason:
          another checkpoint format, a damaged file, a meta that does not
          parse. Not the same as {!No_autosave}: the next call that runs the
          guest replaces it. *)

(** What a slot holds, as far as it can be said: its status, or that the file
    is there and will not read. *)
type held_autosave =
  | Held of autosave_status
  | Held_unreadable of string

(** What a caller of {!load} or {!restore} agrees to. The first autosave of a
    new machine copies [autosave_slot] to [autosave_prev_slot], replacing what
    that slot held; so starting a machine is the act that discards the
    previous autosave, and this is the consent for it. With no previous
    autosave nothing is discarded: the autosave moves into the slot and
    survives there, and no consent is asked. A restore of [autosave_slot] or
    [autosave_prev_slot] continues that file's history and discards nothing,
    so it is never asked either. *)
type previous_autosave_consent = Dos_save_laws.consent =
  | Keep_previous_autosave
      (** Refuse with {!error.Would_discard_previous_autosave} when starting
          would discard the previous autosave: both files are there, readable
          or not. *)
  | Discard_previous_autosave
      (** The caller was told what the previous autosave holds and lets the
          start replace it. *)

type error =
  | Activity_disabled
  | Activity_unobserved
  | No_machine
      (** nothing is loaded. With no machine the lane holds no checkpoint
          directory, so it cannot say whether an autosave could be restored;
          the tool layer looks that up ({!lookup_autosave}) and leads with
          [masc_dos_restore] when one exists. *)
  | Invalid_request of string  (** the caller's arguments *)
  | Unreadable of string
      (** a file that is there and will not read, or one that will not be
          written or removed. Nothing was changed. A path that does not exist
          is [Invalid_request] — the caller named it. *)
  | Held_by of string
      (** another caller holds the controller; nothing was done. *)
  | Guest_fault of string
      (** the program ran an instruction the emulator does not implement.
          The machine stays loaded, stopped at that instruction. *)
  | Mark_gone of string
      (** {!load} or {!restore} failed before it replaced the machine, and
          {!resume_mark_path} is not there: the call had removed it by then,
          or it was never set. The machine that was loaded goes on. *)
  | Unsaveable of string
      (** {!save} found the machine in a state a checkpoint cannot carry
          (a value outside the snapshot's ranges, or two fields that
          disagree). Nothing was written. *)
  | Checkpoint_refused of Machine_checkpoint.error
      (** {!restore} found no checkpoint by that name, or one it will not
          read: another machine's, another format's, or corrupt. Nothing
          changed. *)
  | Other_program of { expected : string; loaded : string }
      (** {!press_into} was asked for the program kept under [expected], and
          the one loaded is kept under [loaded]; nothing was pressed. *)
  | Would_discard_previous_autosave of held_autosave Dos_save_laws.discard
      (** {!load} or {!restore} was called with {!Keep_previous_autosave} and
          starting the machine would replace the previous autosave: [previous]
          is what it would discard, [current] the autosave that would move into
          its place. Nothing was done and both files are as they were. *)
  | No_room of Machine_checkpoint.no_room
      (** {!save} under a new name found the cap's worth of named slots
          kept, or could not count them. Nothing was written and nothing was
          removed. *)

val error_to_string : error -> string

val reach : error -> Machine_pad_laws.reach
(** How far the call got that failed with this error. What becomes of the
    controller, and what the caller is told of the effect, both follow from it
    ({!Machine_pad_laws.ending_of}). *)

val install_activity_observer : (unit -> Machine_configuration.activity) option -> unit
(** Install the published Runtime observer. [None] means unobserved, so new
    execution is refused. Installation never changes the machine itself. *)
val activity : unit -> Machine_configuration.activity
(** Lock-free activity reading. New execution is admitted once at entry; already
    admitted work finishes even if activity changes while it waits/runs.
    Inspection, checkpoint saving, eject and controller release remain available. *)

val max_steps_per_call : int
(** 4,000,000 machine steps per call. Idle wait clocks also consume this
    resource budget; elapsed host time depends on the workload. *)

val boot_steps : int
(** Machine-step allowance at {!load} before the first observation, stopping early
    if the program asks for a key. A DOS program reaches its title screen in
    its own time; this is the budget for getting there. *)

type core = {
  source_digest : string;
      (** the linked ocaml-dos core's own identity: a digest of its [lib/]
          sources, computed by its build ([Dos_core_identity]). Not a
          commit — an opam install has no history to ask. *)
  pinned_source_digest : string;
      (** the digest of the core at the CI pin, [OCAML_DOS_SHA] in
          [scripts/opam-pin-external-deps.sh]. *)
  matches_pin : bool;
      (** the two digests are equal. [false] means this server runs a
          different core from the one CI builds against — an older opam
          copy, or a vendored checkout on another branch. *)
}
[@@deriving yojson]
(** Which DOS core this server was built with. A server built without its
    vendored copy links whatever opam installed, which can lack a fix the
    games depend on while every masc build field stays the same. *)

val core : core

type autosave =
  | Not_attempted
      (** nothing was written: the program has exited, so there is nothing to
          resume, or the call goes on holding a key ({!press_timed}) *)
  | Autosaved  (** the machine is in the {!autosave_slot} checkpoint *)
  | Autosave_failed of string
      (** the write did not reach disk, or {!resume_mark_path} could not be
          written or removed to match, with the reason. The call itself
          happened: the guest moved either way. *)

type ran = {
  steps_run : int;  (** machine-step budget consumed, including idle waits *)
  instructions_run : int;  (** guest instructions executed; idle waits excluded *)
  elapsed_cycles : int;  (** emulated CPU clocks, including idle waits *)
  settled : bool;
      (** The screen came to rest: since the last reading that showed a screen
          memory this run had not shown before, the guest had polled an empty
          keyboard in {!rest_readings} readings. Fewer steps than
          {!rest_readings} times {!settle_chunk} cannot show it. A click tells
          it of the run after the button is up. {!load} asks for less:
          one reading with a poll and the screen of the reading before it.
          This does not prove that a game finished a transition or reached its
          next prompt. Always false with [until_ready=false]; otherwise false
          means no such observation was reached before the machine-step
          allowance or program exit. *)
  input_requests : int;
      (** Empty-ring reads during this call, including nonblocking polls and
          direct BIOS ring reads. This count does not prove input readiness. *)
  keys_pressed : int;
      (** keys this call delivered. {!step} and {!load} press nothing, so it
          is zero there. Below the number {!press} or {!type_text} was given,
          the sequence stopped without a settling observation, ran in
          [until_ready=false] mode, reached its step ceiling, or met a key that
          the input ledger did not take ({!ran.unsaved} says so). The remaining
          suffix was not recorded and never entered the ring. Read the screen
          before deciding whether to send it; delivery is not guest acceptance. *)
  unsaved : string list;
      (** What did not reach disk during this call, one line each with the
          reason. A file the program wrote is no reason to send the same keys
          again: they went in, and the guest moved. The other line there can be
          is the first key that the input ledger did not take after an earlier
          one went in. That key and the ones after it were not pressed, and may
          be sent once the screen has been read. *)
  autosave : autosave;
      (** what the checkpoint written at the end of this call did. Only a call
          that ran to an answer writes one: a fault and a refusal leave the
          previous autosave as it was, because the machine they leave is not
          one worth resuming. *)
}

type boot_fault =
  | Unimplemented_instruction of string
      (** the program ran something the core does not implement, with the
          core's message *)
  | Core_exception of string
      (** the core raised while the program ran (a malformed EXEC child, for
          one), with the exception *)

type boot =
  | Booted of ran
  | Boot_faulted of boot_fault
      (** the boot stopped on a fault. The machine is installed, stopped
          where it was, and the loader holds the controller; the screen shows
          how far it got. No autosave was written, so the previous one stays.
          {!load} announces and returns [Ok] whichever way the boot ends. *)

val settle_chunk : int
(** Instructions between two screen readings while waiting for {!ran.settled}. *)

val rest_readings : int
(** Readings with an empty keyboard poll, since the last new screen, before a
    call returns {!ran.settled}. *)

val escapes : string -> bool
(** A name that is a path or a drive rather than one plain file name: a
    separator, a colon, [..] or a leading dot. The program inventory refuses
    such names, and a file the guest creates under one is never written to
    the saves directory. *)

type image
(** A program image the loaders can place: an MZ or ZM signature makes it an
    EXE, anything else a COM, by the image's own bytes and not the file name. *)

val image_of_bytes : program_name:string -> string -> (image, error) result
(** Checks what the core's loaders would otherwise meet as an exception: an
    empty image, and an EXE the core says it cannot load
    ([Dos_machine.exe_payload_bytes]). It also refuses two images the loader
    would accept and damage: a COM longer than {!max_com_bytes}, whose tail the
    loader overwrites with a return word, and an EXE module longer than
    {!max_exe_payload_bytes}, whose tail wraps onto address 0. Anything refused
    is [Invalid_request] naming [program_name]. *)

val max_com_bytes : int
(** 65,278: the largest COM image that leaves the return word the loader
    plants at PSP:FFFE outside it. The loader itself accepts more and
    overwrites the tail. *)

val max_exe_payload_bytes : int
(** The most program an EXE module may carry after its header: the memory above
    the lowest place the loader puts an image. The loader accepts more and
    wraps the rest onto address 0. *)

type prepared_load
(** In-memory validated guest and save snapshot. No open file handles; discarded
    preparations are reclaimed normally. An admitted commit attempt consumes the guest. *)
val prepare_load :
  ledger_dir:string -> saves_dir:string -> checkpoint_dir:string ->
  previous_autosave:previous_autosave_consent ->
  program_name:string -> program_bytes:string -> files:(string * string) list ->
  (prepared_load, error) result
val commit_load :
  who:string -> prepared_load -> announce:(unit -> unit) ->
  (observation * boot, error) result
(** Rechecks activity, current controller and the save snapshot's lane counter
    under the lane lock before changing the ledger or installing the guest.
    A boot fault is returned as {!Boot_faulted} and recorded in
    {!recent_activity}. *)

val load :
  who:string ->
  ledger_dir:string ->
  saves_dir:string ->
  checkpoint_dir:string ->
  previous_autosave:previous_autosave_consent ->
  program_name:string ->
  program_bytes:string ->
  files:(string * string) list ->
  announce:(unit -> unit) ->
  (observation * boot, error) result
(** Creates the workspace machine, replacing any previous one. The new
    machine's first autosave replaces the previous autosave in
    [checkpoint_dir], so when both that and the autosave are there the load is
    {!Would_discard_previous_autosave} unless [previous_autosave] is
    {!Discard_previous_autosave}, and nothing changes. The check happens in
    {!prepare_load}, before the machine is built. A ledger that cannot be
    started leaves the current machine and its controller as they are, without
    the resume mark ([Mark_gone]). The loader is
    chosen by the image's own bytes — an MZ signature is an EXE, anything
    else is a COM — not by the file name, so a misnamed image still boots the
    way DOS would boot it.

    [files] are (name, contents) the guest can open by name, case-insensitively.
    The ledger is [ledger_dir/ledger.jsonl], truncated: a new machine starts a
    new ledger. Loading is not evidence that the program reaches a screen —
    read the observation.

    Two names that differ only in case are refused: DOS folds filenames, so
    the guest would see one of them and the observation would list both.

    [saves_dir] holds what this program wrote on earlier machines. Its files
    are mounted over [files] of the same DOS name, and every call that runs
    the guest writes a file whose contents changed back to it, so a game's
    own save survives an eject and a server restart. A save that cannot be
    written is listed in {!ran.unsaved}. A file the program deletes is not
    carried: the next load mounts the inventory copy again. A save directory
    that will not read is [Unreadable].

    [announce] runs while the machine's lock is still held, once this machine
    is the workspace's and has booted. Announcements therefore reach whoever
    reads them in the order the machines actually changed. It must not call
    back into this module — the lock is not reentrant. *)

val eject : who:string -> announce:(unit -> unit) -> unit -> (unit, error) result
(** Drops the workspace machine. Its autosave stays restorable with {!restore},
    but {!resume_mark_path} is removed first, so a restart does not bring it
    back; a mark that cannot be removed refuses the eject with [Unreadable].
    [announce] runs under the same lock as {!load}'s, with the same
    restriction. *)
val release_left : holder:string -> announce:(unit -> unit) -> (bool, error) result
(** Frees the controller if [holder] still has it, and says whether it did.
    For a holder whose Keeper stopped and so can never pass: the caller
    decides that from Keeper state, which this module does not read.
    [announce] runs under the machine's lock, as {!load}'s does. *)

val screen : unit -> (observation, error) result

val check_key_name : string -> (unit, string) result
(** Whether {!press} knows [name] ({!Dos_machine.key_of_string}), without a
    machine: a layout that names keys is checked when it is read. *)

type frame = {
  width : int;
  height : int;
  rgb : string;
  watches_keys : bool;  (** as in {!observation} *)
}
(** The frame as the display would show it: [width * height] pixels, three
    bytes each, rows top to bottom. *)

val capture : unit -> (observation * frame, error) result
(** {!screen} and the frame it describes, read under one lock, so the two
    cannot come from different moments. The frame is what a Keeper with
    vision reads: a VGA game's Korean menus are glyphs in pixels, which
    [frame_ascii]'s luminance cells cannot spell. *)

type identified_capture = {
  incarnation : string;
      (** Fresh on every load. Reads and time leave it alone. *)
  observation : observation;
  frame : frame;
  input_count : int;
  input_ledger : entry list;
      (** Newest first, every input through [input_count], read with the
          frame under the same lock. *)
}

val capture_with_identity : unit -> (identified_capture, error) result
(** {!capture} with the machine's identity and input history, for a Lane
    Add-on source ([dos_capture]). Never advances the machine. *)

(** {1 Spectating} — one read a watcher can repeat cheaply. *)

type change_mark = Machine_live_publication.change_mark = {
  count : int;
      (** The machine change counter. A completed run raises it even when
          the guest faults before [steps] moves. {!load} also raises it when
          installing a new machine, and {!eject} when removing it. Refused
          calls and {!pass} leave it alone. Nothing resets it in this process;
          after a restart {!live} also compares the incarnation. *)
  incarnation : string;  (** as in {!identified_capture} *)
}

type 'mark publication = 'mark Machine_live_publication.t =
  | No_screen
  | Stable of 'mark
  | Running of 'mark
type published_state = change_mark publication

val current_publication : unit -> published_state
(** An atomic, lock-free read. [Running] is published before a run can mutate
    the guest; a spectator must then use {!live} on a systhread and wait for
    the final frame. [Stable mark] permits an immediate unchanged answer for
    the same mark. A refused call restores [Stable] without raising the count. *)

type live =
  | Nothing_loaded  (** no machine: nothing to watch *)
  | Unchanged of change_mark
      (** [since] names the current count and the current incarnation *)
  | Changed of change_mark * frame
      (** [since] was absent, or its count or incarnation differs *)

val live : since:change_mark option -> live
(** Reads the count, the incarnation and, when either differs from [since],
    the frame under one hold of the machine lock, so a [Changed] mark always
    names its pixels. Never runs the guest or writes anything. A run can hold
    the lock for a whole call (up to {!max_steps_per_call} machine steps), so
    an Eio caller uses {!current_publication} first and runs this in
    [Systhread_host.run] when it sees [Running] or a different mark. *)

type sound_clip = {
  origin : int;
      (** The CPU cycle this machine's sample 0 starts at: the cycle its load
          or restore made it at. *)
  first_sample : int;
      (** This clip's first sample, counted from [origin]. The next clip
          starts at [first_sample] plus this clip's samples. *)
  rate : int;  (** Samples a second, {!Dos_audio.opl2_rate}. *)
  pcm : string;  (** Signed 16-bit little-endian mono samples. *)
}
(** The PC speaker's sound between two observations ({!Dos_audio}). *)

val live_with_sound : unit -> (change_mark * frame * sound_clip) option
(** The current mark, its frame and its sound under one hold of the machine
    lock; [None] with no machine. Reading seals the samples every completed
    run made since the last such read into the mark's clip, and a second read
    of the same mark returns the same clip. A load, a restore and an eject
    start a new incarnation with no samples. Never runs the guest; like
    {!live}, it waits for a run that holds the lock. *)

val install_sound_keep : int option -> unit
(** [Some n] ([n > 0]): the most samples one observation can carry. Samples wait for
    the next observation, and older ones past [n] could never be sent, so a
    run drops them; the next clip then starts later and shows the gap. [Some n]
    with [n <= 0] drops every waiting sample without buffering. [None] keeps
    every sample until it is read. The worker installs its reply limit's count,
    or [Some 0] when sound capture is disabled; nothing else changes. *)

val sound_samples : sound_clip -> int
val sound_wav : sound_clip -> string
(** The clip as one WAV file, with {!Dos_audio.wav_header}'s 44 bytes. *)

val entry_json : entry -> Yojson.Safe.t
(** One ledger line: [{"step", "who", "key"}], the shape written to
    [ledger.jsonl]. *)

(** {1 The controller}

    One machine, several players: a hotseat game such as 삼국지3 asks each
    human ruler in turn at the same keyboard. The controller says whose hands
    are on it. {!load}, {!eject}, {!step}, {!press}, {!click} and
    {!type_text} from anyone but the holder are refused with [Held_by] before
    anything happens; reading ({!screen}, {!capture}, {!peek}) needs no
    controller. A free controller goes to whoever next moves the machine, and
    stays with that caller when the run breaks off: the machine may have moved
    ({!reach}). A call that changed nothing takes no controller. {!load} gives
    the new machine's to its loader. *)

val pass :
  who:string -> to_:string option -> announce:(unit -> unit) ->
  (observation, error) result
(** The holder (or anyone, while it is free) hands the controller to [to_],
    or frees it with [None]. [announce] runs under the machine's lock, as
    {!load}'s does. *)

val step :
  who:string -> steps:int -> until_ready:bool -> (observation * ran, error) result
(** Advances up to [steps] (1..{!max_steps_per_call}) with no key pressed.
    With [until_ready], stops once {!ran.settled} holds. Without it, runs
    the machine-step allowance unless the program exits. Neither mode proves
    a game's next prompt. *)

val press :
  who:string -> keys:string list -> steps:int -> until_ready:bool ->
  (observation * ran, error) result
(** With [until_ready=true], puts keys in the BIOS ring in turn. The next key
    goes in at the first reading where the guest has polled an empty keyboard
    and the screen is unchanged; without one, the rest stay unsent. After the
    last key the machine advances until {!ran.settled} or [steps] is spent.
    Neither guarantees the game's prompt.
    With [until_ready=false], injects only the first key and runs [steps]
    unless the program exits. Remaining keys are unsent, even if keyboard
    polling and a stable screen are observed. Key names
    are {!Dos_machine.key_of_string}'s: the arrows, home and page keys,
    insert, delete, enter, esc, space, tab, backspace, F1-F10, or one
    character. A name the machine has no key for is refused before anything
    is pressed. *)

val press_into :
  saves_name:string -> who:string -> keys:string list -> steps:int -> until_ready:bool ->
  (observation * ran, error) result
(** {!press}, only while the loaded program is the one kept under
    [saves_name] ({!observation.saves_name}); another is [Other_program] and
    nothing is pressed. The check is made under the machine's lock, where
    the keys go in, so a program loaded after the caller read the screen is
    refused rather than handed keys meant for the one before it. *)

type timed = {
  hold_frames : int;  (** how long the keys stay down *)
  frames : int;
      (** how long the call runs, the hold included; for each key with
          [sequence] *)
  sequence : bool;  (** one key after another instead of all together *)
}
(** A press that says how long it lasts, in 1/60 s of the machine's time, with
    the words and the rules of the MSX lane's press. *)

val max_frames_per_call : int
(** A press or a step said in frames. It is no less than the longest call said in
    machine steps: the 1,506 recorded ones that spent all
    {!max_steps_per_call} ran 286 to 379 frames (2027-01-01 and 01-02). *)

val step_frames : who:string -> frames:int -> (observation * ran, error) result
(** {!step} for exactly [frames] (1..{!max_frames_per_call}), unless the program
    exits. {!ran.settled} is always false. *)

val press_timed :
  ?hold_id:string -> who:string -> keys:string list -> timed -> (observation * ran, error) result
(** Runs exactly the time it says, whatever the program does with it, unless
    the program exits: {!ran.settled} is always false and {!ran.keys_pressed}
    the number of keys. The whole call is at most {!max_frames_per_call}
    frames, and one ledger line. Beside the key names of {!press}, [shift],
    [ctrl] and [alt] are keys here, by themselves.

    The machine runs only inside a call, so a key that is down at the end of
    this one and named again first in the next never went up for the program.
    To hold a key for longer than a call, pass [hold_frames] equal to [frames]
    and the same keys again. Any other call lets the key go as it begins, and
    {!pass} and {!release_left} let it go at once. With [sequence] every key
    goes up before the next one goes down, and the last before the call ends.

    A call that ends with its keys down writes an autosave once for each second
    of the machine's time, and otherwise none ([Not_attempted]); the one in
    which they go up writes it, and so does a controller that changes hands.

    A viewer can give a continuous press a fresh [hold_id] and use it on
    each piece of that press. A different id starts a new press.

    A program that reads characters gets a held key again 500 ms after it went
    down and then 10.9 times a second, as from a PC keyboard. It gets the key's
    own character, whatever modifier is held by itself beside it. *)

val press_timed_into :
  ?hold_id:string -> saves_name:string -> who:string -> keys:string list -> timed ->
  (observation * ran, error) result
(** {!press_timed} with the check of {!press_into}. *)

val release_hold : who:string -> hold_id:string -> (observation * ran, error) result
(** Let go and save without running a step or giving up the controller.
    Only the current holder can end its matching press. Late requests
    cannot release keys from a new press or another machine. *)

val expire_hold : now:(unit -> Mtime.t) -> Mtime.span option
(** A named hold expires 30 seconds after its last accepted piece.
    Release and save it if due, otherwise return the time remaining.
    No named hold gives [None]. The check and release share the machine lock. *)

val watch_holds : sleep:(Mtime.span -> unit) -> 'a
(** Run one worker fibre until cancelled. Wait for a named press when
    there is none, then wake at the deadline and recheck for renewals. *)

val click :
  who:string -> x:int -> y:int -> buttons:int -> steps:int ->
  (observation * ran, error) result
(** Sets the mouse and runs. The mouse is state, not a queue: the cursor and
    buttons stay where they are put until the next call moves them. A click
    ([buttons] a mask of 1 left, 2 right and 4 middle, so 3 presses left and
    right together) is button down, run, button up, run, in one
    call — the up half always runs so the button is never left held. A move
    ([buttons = 0]) sets the position and runs once. Coordinates are frame
    pixels and must land inside the frame; [steps] is the shared ceiling of
    the whole call, as in {!press}. A program that polls the mouse rather
    than asking the BIOS for keys never reaches {!settled}; its clicks read
    as [settled = false] with the budget spent, which is the expected shape
    for a game driven this way. The action is appended to the ledger like a
    key, so a replay reproduces it. *)

val type_text :
  who:string -> text:string -> steps:int -> until_ready:bool ->
  (observation * ran, error) result
(** Types the characters of [text] in turn, as {!press} does with one-character
    keys. With [until_ready=false], only its first character is injected.
    For a name a program is asking for, not for menu navigation. *)

type address
(** A physical address the machine has: 0x00000 to 0xFFFFF. *)

val address_of_int : int -> (address, error) result
(** [Invalid_request] outside the range. *)

val address_to_int : address -> int

val peek : address:address -> length:int -> (string, error) result
(** Reads [length] (1..{!peek_max_bytes}) bytes from a physical address as hex
    pairs. Read-only: writing is the cheat the lane refuses. *)

val peek_max_bytes : int

(** {1 Checkpoints}

    The whole machine under a name, kept in [dir] by {!Machine_checkpoint}:
    the core's state (CPU, memory, devices, mounted files and open handles,
    from [Dos_snapshot]), the program's name, the step count and the input
    ledger. A checkpoint survives a server restart. *)

val checkpoint_format : int
(** The lane's checkpoint format, compared on {!restore}; the machine bytes
    carry the core's own. The core identity is written beside both, to be
    shown and never compared. *)

type named_slot
(** A slot name a caller chose: never one the lane writes itself. *)

val callers_own : Machine_checkpoint.slot -> named_slot option
(** The slot, when a caller may save under it and delete it
    ({!Machine_checkpoint.callers_own}). [None] for {!autosave_slot} and
    {!autosave_prev_slot}, in any letter case. *)

val classify_slot : Machine_checkpoint.slot -> named_slot Dos_save_laws.slot
(** What a restore of the slot continues. {!autosave_slot} and
    {!autosave_prev_slot} are the lane's own in any letter case. *)

type replaced =
  | Fresh_slot
  | Replaced of autosave_status
      (** the slot held a checkpoint: its program, steps, saver and time,
          read just before the write replaced it *)
  | Replaced_unreadable of string
      (** a file was there that this server could not read, with the reason *)

val save :
  who:string ->
  dir:string ->
  slot:named_slot ->
  cap:Machine_checkpoint.slot_cap ->
  (observation * replaced, error) result
(** Writes the machine to [slot], replacing what was there, and says what
    that was. Needs no controller and does not move the machine: anyone
    watching may save. The type keeps a manual save off the two slots the lane
    writes itself. A slot that was not there takes room under [cap], counted
    under the lane's lock with the lane's own two slots left out: past it, or
    when the slots cannot be counted, the save is {!No_room}. *)

type deleted =
  | Deleted of autosave_status
      (** the slot held a checkpoint: its program, steps, saver and time, read
          just before the unlink *)
  | Deleted_unreadable of string
      (** a file was there that this server could not read, with the reason *)

val delete :
  who:string ->
  dir:string ->
  slot:named_slot ->
  (deleted, Machine_checkpoint.removal_error) result
(** Removes a named slot's file, whatever it holds, and says what it held.
    Needs no machine and no controller, and takes the lane's lock, so in one
    worker it cannot land between a save's count and its write. The type
    keeps it off the two slots the lane writes itself. *)

type prepared_restore
(** Validated guest snapshot owning one uniquely named staged ledger file.
    The caller must scope it with {!discard_prepared_restore}, including when
    controller admission refuses. Commit and discard claim ownership atomically. *)
val prepare_restore :
  dir:string -> slot:Machine_checkpoint.slot ->
  previous_autosave:previous_autosave_consent -> ledger_dir:string ->
  saves_dir_of:(string -> string) -> (prepared_restore, error) result
val discard_prepared_restore : prepared_restore -> unit
(** Discard an unconsumed preparation. Idempotent after commit/discard; only its
    temporary path is removed, never the installed ledger. IO cleanup failures
    propagate to the owner, which must report them without masking cancellation. *)
val commit_restore :
  who:string -> prepared_restore -> announce:(unit -> unit) -> (observation, error) result
(** Rechecks activity and the current controller under the lane lock, consumes
    the prepared guest once, then renames the already-written ledger and replaces
    lane state. No ledger serialization or full-file write occurs under admission.
    A controller/activity refusal leaves ownership with the scoped caller. *)

val restore :
  who:string ->
  dir:string ->
  slot:Machine_checkpoint.slot ->
  previous_autosave:previous_autosave_consent ->
  ledger_dir:string ->
  saves_dir_of:(string -> string) ->
  announce:(unit -> unit) ->
  (observation, error) result
(** Replaces the workspace machine with the one saved in [slot], with or
    without a machine loaded. Allowed when the controller is free or held by
    [who], as {!load} is, and [who] holds the restored machine's. The
    restored machine is a new incarnation and raises the change count. The
    ledger file is rewritten to the checkpoint's ledger, so the next key
    continues it.

    The program's saves directory, [saves_dir_of] the saved program's saves
    name, is left as it is: the restored machine's files count as already
    kept, so nothing is written there until the guest writes again. A newer
    save a game wrote after the checkpoint is not overwritten by restoring an
    older one.

    A machine restored from a named slot is a new incarnation: its first
    autosave copies the autosave to {!autosave_prev_slot}, replacing the
    previous autosave, as a loaded machine's does. So the same consent is
    asked: with both the autosave and the previous autosave on disk, restoring
    a named slot is {!Would_discard_previous_autosave} under
    {!Keep_previous_autosave}. A restore of either lane-owned slot is never
    asked, because it continues the history whose last save is that file and
    discards nothing. The machine restored from {!autosave_slot} writes its
    autosaves there and leaves {!autosave_prev_slot} as it is, as an
    uninterrupted machine does. The machine restored from
    {!autosave_prev_slot} already holds what its first autosave replaces. A
    slot that does not exist is not asked about; the read reports it. A
    commit asks again with the files as they are then, and refuses when the
    previous autosave was replaced since {!prepare_restore}. The slot is
    classified once ({!classify_slot}, without
    case): a lane-owned slot reads and counts its own file however it was
    spelled, so [AUTOSAVE] restores {!autosave_slot}'s file and never a file
    by that spelling.

    Everything is read and checked first; on any error the current machine,
    its ledger and its controller are untouched. The resume mark is removed
    last, before the ledger takes its place; a failure after that is
    [Mark_gone]. [announce] runs under the machine's lock, as {!load}'s does. *)

val checkpoints :
  Machine_checkpoint.listing ->
  dir:string ->
  (Machine_checkpoint.listed Machine_checkpoint.page, error) result
(** {!Machine_checkpoint.list}: one page of the checkpoints, newest first. *)

(** {2 Autosave}

    A fixed slot. A worker resumes it as it starts when {!resume_mark_path}
    says it holds the machine that was running ({!resume_autosave}); with no
    machine loaded after that, the tool layer offers it back
    ({!lookup_autosave}). *)

val autosave_slot : Machine_checkpoint.slot
(** The one name autosave writes to. Parsed once from a literal that always
    validates, so every caller shares this value instead of the string. *)

val autosave_prev_slot : Machine_checkpoint.slot
(** Where an incarnation's first autosave copies whatever {!autosave_slot}
    already held, before writing its own state there. That file is the
    previous incarnation's own last save -- a {!load}'s or a named
    {!restore}'s first autosave must not erase it silently. The copy replaces
    what this slot held, which is why such a start asks for
    {!previous_autosave_consent} when both files exist. A machine restored
    from {!autosave_slot} makes no copy. Listed and restorable
    like any other slot ({!checkpoints}, {!restore}); nothing offers it back
    on its own the way {!lookup_autosave} offers {!autosave_slot}, and
    {!resume_autosave} never falls back to it. *)

val lookup_autosave : dir:string -> autosave_lookup
(** What the autosave slot holds, read through {!Machine_checkpoint}'s header,
    meta and the snapshot header -- never through {!restore}, which would
    reconstruct the whole guest machine just to say who saved it last. This is
    an offer to resume, never a fact anything depends on. *)

val lookup_previous_autosave : dir:string -> autosave_lookup
(** {!lookup_autosave} for {!autosave_prev_slot}. After a restart this can be
    all that is left of a campaign. *)

val resume_mark_path : dir:string -> string
(** The file beside the autosave in [dir] that records one durable fact: the
    autosave holds the running machine's latest state. It is a record, not a
    gate: no call is refused because of it. A machine writes it after a
    successful autosave. It is removed when the autosave stops holding what
    the machine is: a {!load}, a {!restore} of any slot but {!autosave_slot},
    an exited program, a failed autosave, a run that ends without an autosave
    (a guest fault, an exception), and {!eject}. A load, such a restore and an
    eject that cannot remove it are refused with [Unreadable] and change
    nothing; the other removals that fail are reported in the call's answer
    ({!ran.autosave}, the error) or, for an exception, on {!recent_activity}.
    A {!step}, {!press}, {!click} or {!type_text} that broke off says the same
    way that the mark is gone. A load or a restore that fails after the removal
    says so too ([Mark_gone]); the machine that goes on writes the mark again
    with its next autosave. No checkpoint
    listing shows it. *)

(** What {!resume_autosave} found and did. *)
type resume =
  | Nothing_to_resume
      (** no {!resume_mark_path}, or no file at {!autosave_slot}: the machine
          that wrote the autosave was not running when the worker stopped.
          Nothing is loaded and nothing is reported. *)
  | Machine_loaded  (** a machine is already loaded; it is left as it is *)
  | Resumed of observation  (** the autosave is the workspace machine; the controller is free *)
  | Not_resumed of error
      (** the mark and the autosave are there, and the restore was refused,
          with the reason: machine activity is off or unobserved, or the file
          will not read. Nothing is loaded, both autosave files are left as
          they were, and {!autosave_prev_slot} is not tried. *)
  | Resume_raised of string
      (** the mark and the autosave are there, and the restore raised, with
          the exception. As with [Not_resumed], nothing is loaded and both
          autosave files are left as they were. *)

val resume_autosave :
  dir:string -> ledger_dir:string -> saves_dir_of:(string -> string) -> resume
(** {!restore} of {!autosave_slot} that nobody asked for: a worker does this
    once as it starts, so a restart does not leave the shared machine
    unloaded. It is tried only when {!resume_mark_path} is there. It is the
    same preparation and commit as {!restore}, admitted only while no machine
    is loaded, and the restored machine's controller is free, as after
    {!pass} with [None]: whoever next moves the machine takes it. [dir],
    [ledger_dir] and [saves_dir_of] are as in {!restore}.

    As every restore of the autosave does, the resumed machine continues the
    history whose last save is that file: its autosaves replace
    {!autosave_slot}, {!autosave_prev_slot} stays as uninterrupted play
    leaves it, and the mark stays. Nothing is asked.

    A resume, and a restore that was refused or raised with the reason, each
    put a line on {!recent_activity}. An exception from the restore, other
    than cancellation, is [Resume_raised] and does not escape. Nothing is
    announced. *)

val ledger : unit -> entry list
(** Oldest first. Empty when no machine is loaded. *)

val int_trail_json : unit -> Yojson.Safe.t
(** The last guest INT entries (newest last, oldest first, up to 64) as JSON
    objects with [vector], [ax], [bx], [cx], [dx] -- the view dosboot's
    --int-trace streams, read after the fact. The trail is written only while
    the lane lock is held and this read takes the same lock briefly, so call
    it from outside a locked lane path (a tool entry point, never from inside
    [screen]). It spans machines on purpose: after an eject or a failed boot,
    the previous machine's last calls are the answer to "why is it blank". *)

val recent_activity : unit -> Machine_action_feed.entry list
(** The last {!Machine_action_feed.cap} things a Keeper did to this Lane -- load,
    step, press, click, type, save, restore, pass and eject, newest first --
    for a spectator, not for replay: unlike {!ledger} this is not scoped to
    the current machine. It spans a [load] or [restore] (one more line on the
    same feed, not a fresh one) and outlives an [eject] (the ejection itself
    is on it), so it can be non-empty with no machine loaded. Lock-free:
    unlike {!ledger} it may be called from a fiber that must not block on a
    press or step in flight. *)
