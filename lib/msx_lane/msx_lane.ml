(* The workspace MSX machine and its input ledger. See msx_lane.mli. *)

(* 순수 판별 코어를 lane 의 namespace 로 올린다 (mli 재노출용). *)
module Screen_change = Screen_change

(* Which keys go down and up, and which disk is in the drive:
   proofs/msx_play/MsxPlayLaws.v. *)
module Play = Msx_play_laws

(* The function keys the keyboard matrix has: the core's type takes any number.
   Every printable character is listed, and whether it has a place in the matrix
   is asked when it is pressed. *)
type function_number = int
let all_of_function_number = [ 1; 2; 3; 4; 5 ]
type printable = char
let all_of_printable =
  let first = Char.code '!' and last = Char.code '~' in
  List.init (last - first + 1) (fun i -> Char.chr (first + i))
;;

(* The core's type, written out so that [all_of_key] lists every key: a key the
   core adds does not compile here until it is in this list and has a name in
   [key_to_string], and [key_of_string] reads that name. *)
type key = Msx.key =
  | Up
  | Down
  | Left
  | Right
  | Space
  | Trigger_a
  | Trigger_b
  | Shift
  | Ctrl
  | Graph
  | Esc
  | Return
  | Function of function_number
  | Char of printable
  | Backspace
  | Select
[@@deriving enumerate]

type sprite = { index : int; x : int; y : int; pattern : int; color : int }

type slot2_sound_cartridge = Scc | Scc_snatcher | Scc_sd_snatcher | Scc_expanded
[@@deriving enumerate]

type sound_cartridge = Fm_pac | Beside_a_disk of slot2_sound_cartridge
[@@deriving enumerate]

let mapper_of_slot2_sound_cartridge : slot2_sound_cartridge -> Msx.cart_mapper = function
  | Scc -> Msx.Scc_cart
  | Scc_snatcher -> Msx.Scc_plus Scc_plus.Snatcher
  | Scc_sd_snatcher -> Msx.Scc_plus Scc_plus.Sd_snatcher
  | Scc_expanded -> Msx.Scc_plus Scc_plus.Expanded
;;

let sound_cartridge_to_string = function
  | Fm_pac -> "fmpac"
  | Beside_a_disk cartridge -> Msx.mapper_name (mapper_of_slot2_sound_cartridge cartridge)
;;

let sound_cartridge_of_string text =
  match
    List.find_opt
      (fun cartridge -> String.equal (sound_cartridge_to_string cartridge) text)
      all_of_sound_cartridge
  with
  | Some cartridge -> Ok cartridge
  | None ->
    Error
      (Printf.sprintf "unknown sound cartridge %S: use %s" text
         (String.concat ", " (List.map sound_cartridge_to_string all_of_sound_cartridge)))
;;

type observation = {
  frame : int;
  mode : Msx.display_mode;
  pc : int;
  halted : bool;
  screen_text : string;
  screen_view : string;
  tiles : string list;
  sprites : sprite list;
  cartridge : string option;
  disk : string option;
  sound_cartridge : sound_cartridge option;
}

type entry = { at_frame : int; who : string; key_name : string; down : bool }

type error =
  | Activity_disabled
  | Activity_unobserved
  | No_machine
  | Invalid_request of string
  | Effect_unknown of string
  | Unreadable of string
  | Dependency_unavailable of string
  | No_room of Machine_checkpoint.no_room

let error_to_string = function
  | Activity_disabled -> "machines.msx is off; enable it before new machine work"
  | Activity_unobserved -> "Machine activity configuration is unavailable"
  | No_machine -> "no MSX machine is loaded: call masc_msx_load first"
  | Invalid_request message -> message
  | Unreadable message | Effect_unknown message | Dependency_unavailable message -> message
  | No_room (Machine_checkpoint.Full { kept; cap; to_free }) ->
    Printf.sprintf
      "%d slots are saved and this machine keeps %d, so nothing was written: save over a name \
       already kept, or delete %d of them with masc_msx_delete (masc_msx_restore with no slot \
       lists them)"
      kept (cap :> int) to_free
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

(* NTSC: the VDP runs 262 lines a frame at 60 Hz, the machine [load] boots.
   Every "seconds" figure over frames in the lane and its routes divides by
   this one number. *)
let frames_per_second = 60
let max_frames_per_call = 300
let boot_frames = 45

(* A disk boots through the warm-up replay: this much C-BIOS runs first so the
   F380 inter-slot primitives sit in RAM, then [Msx.boot_disk] replays the Disk
   ROM's second-stage call onto the machine. The cart-INIT path the core also
   wires reboots mid-boot on a game's first stage (ocaml-msx #10), so the lane
   takes the replay -- the path a loader runs to its title screen on. *)
let disk_boot_frames = 720

(* Every file [read_bios] reads from a BIOS directory, each spelled once in
   [bios_file_name]. The reads, the refusal that names a missing ROM and the
   tool's symlink check ([bios_file_names]) all go through it, and
   [all_of_bios_file] lists every constructor, so a file the lane reads cannot
   be left out of the check. The three C-BIOS ROMs come first, in the order
   Msx.create wants them. *)
type bios_file =
  | Main_rom
  | Logo_rom
  | Sub_rom
  | Music_rom_file
      (* C-BIOS's MSX-MUSIC ROM. The core mounts it fourth, at slot 3-1 page 1,
         where software looks for "APRLOPLL" at 0x4018. A BIOS directory may
         lack it: installs before this file was read hold the three above. *)
  | Fmpac_rom_file
      (* The operator's FM-PAC BIOS, for a load that asks for the FM-PAC.
         Panasoft's FM-BIOS is copyrighted: neither the core nor masc ships
         one. *)
[@@deriving enumerate]

let bios_file_name = function
  | Main_rom -> "cbios_main_msx2.rom"
  | Logo_rom -> "cbios_logo_msx2.rom"
  | Sub_rom -> "cbios_sub.rom"
  | Music_rom_file -> "cbios_music.rom"
  | Fmpac_rom_file -> "fmpac.rom"
;;

(* A directory without one of these is no BIOS. The other two are read when
   the directory holds them. *)
let required_bios_file = function
  | Main_rom | Logo_rom | Sub_rom -> true
  | Music_rom_file | Fmpac_rom_file -> false
;;

let required_bios_files = List.filter required_bios_file all_of_bios_file
let main_rom_file = bios_file_name Main_rom
let bios_file_names = List.map bios_file_name all_of_bios_file

let key_to_string : key -> string = function
  | Msx.Up -> "up"
  | Msx.Down -> "down"
  | Msx.Left -> "left"
  | Msx.Right -> "right"
  | Msx.Space -> "space"
  | Msx.Esc -> "esc"
  | Msx.Return -> "return"
  | Msx.Backspace -> "backspace"
  | Msx.Trigger_a -> "trigger_a"
  | Msx.Trigger_b -> "trigger_b"
  | Msx.Shift -> "shift"
  | Msx.Ctrl -> "ctrl"
  | Msx.Graph -> "graph"
  | Msx.Select -> "select"
  | Msx.Function n -> Printf.sprintf "f%d" n
  | Msx.Char c -> String.make 1 c
;;

module Key_names = Map.Make (String)

let keys_by_name = Key_names.of_list (List.map (fun key -> key_to_string key, key) all_of_key)

(* A character is said as "one character" in the refusal, not listed. *)
let named_keys =
  List.filter (fun name -> String.length name > 1) (List.map key_to_string all_of_key)
;;

let key_of_string s : (key, string) result =
  let name =
    match String.lowercase_ascii s with
    | "escape" -> key_to_string Esc
    | "enter" -> key_to_string Return
    | name -> name
  in
  match Key_names.find_opt name keys_by_name with
  | Some key -> Ok key
  | None ->
    Error
      (Printf.sprintf "unknown key %S: use %s, or one character" name
         (String.concat ", " named_keys))
;;

type sound_clip = { origin : int; first_sample : int; rate : int; pcm : string }

type recorder = sound_clip Machine_pcm.t

type machine = {
  m : Msx.t;
  incarnation : string;
  mutable frame : int;
  mutable pixels : (int * int * string) option;
  (* Immutable RGB snapshot for this machine state, guarded by [lock]. *)
  cart : string option;
  disk : string option;
  disk_id : string option;
  media : (string * string) list;
  ledger_path : string;
  mutable entries : entry list;  (* newest first *)
  mutable input_count : int;
  sound : recorder;
      (* Made with [m] by [start_sound]: a load, a restore and a disk change
         each run on a machine whose sound just started, and none carries
         samples over. *)
}

let state : machine option ref = ref None
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

type change_mark = Machine_live_publication.change_mark = { count : int; incarnation : string }

(* The machine change counter a spectator compares against. Process-wide and
   written only while holding [lock]. Nothing resets it: an eject and the
   next load keep counting, so one value never names two different screens
   while the server runs. [advance] publishes Running before the first frame;
   the enclosing operation raises the count on completion, including when it
   raises after partial progress. A call that replaces the machine marks
   right after installing the new one.

   [changes] carries the same count and incarnation, plus whether frames
   are still running. A matching Stable mark may answer without the lock;
   Running always waits for the final frame. Both transitions are published
   under [lock], including when a step raises after partial progress. *)
type 'mark publication = 'mark Machine_live_publication.t =
  | No_screen
  | Stable of 'mark
  | Running of 'mark
type published_state = change_mark publication
let changes = Machine_live_publication.changes ()

let installed () =
  match !state with
  | None -> None
  | Some st -> Some st.incarnation
;;

let publish_running () = Machine_live_publication.publish_running changes ~incarnation:(installed ())
let mark_change () = Machine_live_publication.publish_change changes ~incarnation:(installed ())
let current_publication () = Machine_live_publication.current changes
(* Used only while holding [lock]. An incarnation names a newly installed
   history, including a restore of the exact same checkpoint. *)
let fresh_incarnation () = Random_id.uuid_v7 ()

let with_machine f =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st ->
      Fun.protect
        ~finally:(fun () ->
          match current_publication () with
          | Running _ -> mark_change ()
          | Stable _ | No_screen -> ())
        (fun () -> f st))
;;

let hex2 = Printf.sprintf "%02x"

(* Name table rows for the tile modes: 32 names a row, 24 rows, from R#2. *)
let tiles_of m (mode : Msx.display_mode) =
  match mode with
  | Msx.Graphic1 | Msx.Graphic2 | Msx.Graphic3 | Msx.Multicolor ->
    let regs = Msx.vdp_regs m in
    let nt = (regs.(2) land 0x7f) lsl 10 in
    List.init 24 (fun row ->
      String.concat ""
        (List.init 32 (fun col ->
           let b = Msx.vram_read m (nt + (row * 32) + col) in
           if b = 0 then ".." else hex2 b)))
  | Msx.Text1 | Msx.Text2 | Msx.Graphic4 | Msx.Graphic5 | Msx.Graphic6 | Msx.Graphic7
  | Msx.Undefined _ -> []
;;

(* Sprite attribute table: R#11 A16-A15, R#5 A14-A7; four bytes a slot,
   Y = 0xD0 ends the list. Text modes have no sprites. *)
let sprites_of m (mode : Msx.display_mode) =
  match mode with
  | Msx.Text1 | Msx.Text2 | Msx.Undefined _ -> []
  | Msx.Graphic1 | Msx.Graphic2 | Msx.Graphic3 | Msx.Multicolor | Msx.Graphic4
  | Msx.Graphic5 | Msx.Graphic6 | Msx.Graphic7 ->
    let regs = Msx.vdp_regs m in
    let sat = ((regs.(11) land 3) lsl 15) lor ((regs.(5) land 0xff) lsl 7) in
    let rec go i acc =
      if i >= 32 then List.rev acc
      else begin
        let base = sat + (4 * i) in
        let y = Msx.vram_read m base in
        if y = 0xd0 then List.rev acc
        else
          go (i + 1)
            ({ index = i
             ; y
             ; x = Msx.vram_read m (base + 1)
             ; pattern = Msx.vram_read m (base + 2)
             ; color = Msx.vram_read m (base + 3)
             }
            :: acc)
      end
    in
    go 0 []
;;

let rendered_pixels st =
  match st.pixels with
  | Some pixels -> pixels
  | None ->
      let width, height = Msx.frame_dims st.m in
      let pixels = width, height, Msx.frame_rgb st.m in
      st.pixels <- Some pixels;
      pixels

let sample_screen st =
  let width, height, rgb = rendered_pixels st in
  Screen_change.sample ~width ~height ~rgb
;;

(* Bitmap modes draw their screens into pixels; the name table underneath is
   leftover noise, not what the game drew. Sending it anyway cost ~2 KB per
   observation (measured: 315 keeper screens averaged 3.7 KB), which is what
   drowns the useful fields in a playing keeper's context. Text and tile
   modes keep the name table — there it is the game's text. *)
let display_mode_to_string = Msx.display_mode_to_string

let is_bitmap_mode (mode : Msx.display_mode) =
  match mode with
  | Msx.Graphic4 | Msx.Graphic5 | Msx.Graphic6 | Msx.Graphic7 | Msx.Undefined _ -> true
  | Msx.Text1 | Msx.Text2 | Msx.Multicolor | Msx.Graphic1 | Msx.Graphic2 | Msx.Graphic3
    -> false
;;

(* Read from the machine, not kept beside it: the core's save state carries
   both slots, so a restored checkpoint and the copy a disk change runs on name
   what they hold, however the machine was made. A load plugs at most one sound
   cartridge. In slot 1 that is only an FM-PAC: a PAC is SRAM, not sound, and an
   MSX-AUDIO needs a BIOS ROM no load takes. *)
let sound_cartridge_of_machine m =
  match Msx.slot1 m with
  | Msx.Fmpac_slot1 _ -> Some Fm_pac
  | Msx.Pac_slot1 _ | Msx.Msx_audio_slot1 _ | Msx.Empty_slot1 ->
    let in_slot2 = Msx.cart_mapper m in
    List.find_opt
      (fun cartridge -> mapper_of_slot2_sound_cartridge cartridge = in_slot2)
      all_of_slot2_sound_cartridge
    |> Option.map (fun cartridge -> Beside_a_disk cartridge)
;;

let observe st =
  let mode = Msx.display_mode st.m in
  { frame = st.frame
  ; mode
  ; pc = Msx.dump_pc st.m
  ; halted = Msx.cpu_halted st.m
  ; screen_text = (if is_bitmap_mode mode then "" else Msx.screen_text st.m)
  ; tiles = tiles_of st.m mode
  ; sprites = sprites_of st.m mode
  ; cartridge = st.cart
  ; disk = st.disk
  ; sound_cartridge = sound_cartridge_of_machine st.m
  ; screen_view =
      (match sample_screen st with
       | Ok sample -> Screen_change.view sample
       | Error _ -> "")
  }
;;

let entry_json (e : entry) : Yojson.Safe.t =
  `Assoc
    [ ("frame", `Int e.at_frame)
    ; ("who", `String e.who)
    ; ("key", `String e.key_name)
    ; ("edge", `String (if e.down then "down" else "up"))
    ]
;;

(* The file first: an edge the ledger file did not take is not an input the
   machine's history records, so a checkpoint never carries it. The line sits
   in the channel buffer until it is flushed, and [with_open_gen] closes with
   [close_out_noerr], which drops a failed write (ENOSPC, EIO) without a word.
   Flushing inside makes that failure raise here, before the edge is kept. *)
let append_entry st e =
  Out_channel.with_open_gen
    [ Open_append; Open_creat; Open_wronly ]
    0o644
    st.ledger_path
    (fun oc ->
      output_string oc (Yojson.Safe.to_string (entry_json e));
      output_char oc '\n';
      flush oc);
  st.entries <- e :: st.entries;
  st.input_count <- st.input_count + 1
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

(* A file that is there and will not read (a directory, a permission, a short
   read) is a typed refusal. It happens before the machine is replaced, so the
   previous machine and its ledger are untouched. *)
let read_file_result path =
  try Ok (read_file path)
  with Sys_error message -> Error (Unreadable message)
;;

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    Sys.mkdir dir 0o755
  end
;;

type music_rom = string

type msx_music =
  | Music_rom of music_rom
  | No_music_rom

type fmpac_rom = string

type fmpac_bios =
  | Fmpac_rom of fmpac_rom
  | No_fmpac_rom

type bios_roms =
  { main : string; logo : string; sub : string; music : msx_music; fmpac : fmpac_bios }

type bios =
  | Present of bios_roms
  | Absent

type image =
  | Cartridge_file of string
  | Disk_file of string

(* The core takes MSX-MUSIC's ROM as a power of two up to one 16 KB page and
   raises otherwise (Msx.create_with); a smaller one repeats over the page. *)
let music_rom_max_bytes = 16384

let bios_path ~dir file = Filename.concat dir (bios_file_name file)

(* An optional file that is not there is [None]: a machine without it. A link
   that points nowhere is there too: it fails the read. *)
let read_optional_file path =
  let present =
    match Unix.lstat path with
    | (_ : Unix.stats) -> true
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
    | exception Unix.Unix_error _ -> true
  in
  if not present then Ok None
  else Result.map Option.some (read_file_result path)
;;

(* A file that is there and that the core would not take is refused, never a
   machine without it; the core asks nothing of the ROM but its size. *)
let read_music ~dir =
  let path = bios_path ~dir Music_rom_file in
  let* bytes = read_optional_file path in
  match bytes with
  | None -> Ok No_music_rom
  | Some bytes ->
    let size = String.length bytes in
    if size > 0 && size <= music_rom_max_bytes && size land (size - 1) = 0
    then Ok (Music_rom bytes)
    else
      Error
        (Unreadable
           (Printf.sprintf "%s is %d bytes; an MSX-MUSIC ROM is a power of two up to %d bytes"
              path size music_rom_max_bytes))
;;

(* The core is the judge of an FM-PAC ROM: [Fmpac.create] takes 16, 32 or
   64 KB and names the size otherwise. Asking it here refuses a ROM it would
   not take by its file name, on every load, the way a bad MSX-MUSIC ROM is
   refused; the cartridge each load plugs is made afresh from the bytes. *)
let read_fmpac ~dir =
  let path = bios_path ~dir Fmpac_rom_file in
  let* bytes = read_optional_file path in
  match bytes with
  | None -> Ok No_fmpac_rom
  | Some bytes ->
    (match Fmpac.create (Bytes.of_string bytes) with
     | Ok (_ : Fmpac.t) -> Ok (Fmpac_rom bytes)
     | Error message -> Error (Unreadable (Printf.sprintf "%s: %s" path message)))
;;

(* A directory must hold the whole C-BIOS triple -- a missing logo or sub ROM
   used to board as an empty string and the machine booted with a hole in it,
   which is no evidence of anything. The first file that is not there names
   the refusal. *)
let read_bios ~dir =
  match
    List.find_opt (fun file -> not (Sys.file_exists (bios_path ~dir file))) required_bios_files
  with
  | Some missing -> Error (Unreadable (Printf.sprintf "no %s in %s" (bios_file_name missing) dir))
  | None ->
    let read file = read_file_result (bios_path ~dir file) in
    let* main = read Main_rom in
    let* logo = read Logo_rom in
    let* sub = read Sub_rom in
    let* music = read_music ~dir in
    let* fmpac = read_fmpac ~dir in
    Ok { main; logo; sub; music; fmpac }
;;

let rom_db_file = "softwaredb.xml"

(* A file that is there and is no software database is refused, never a load
   that guesses as if there were none. *)
let read_rom_db ~dir =
  let path = Filename.concat dir rom_db_file in
  let* bytes = read_optional_file path in
  match bytes with
  | None -> Ok None
  | Some xml ->
    (match Rom_db.parse xml with
     | Ok db -> Ok (Some db)
     | Error message ->
       Error (Unreadable (Printf.sprintf "%s is not a software database: %s" path message)))
;;

type guess_reason =
  | No_database
  | Not_listed
  | Listed_without_type
  | Not_emulated of string

type mapper_source =
  | Database
  | Guess of guess_reason

type cartridge_mapper = {
  mapper : string;
  source : mapper_source;
}

(* openMSX's order: the software database names the mapper of a ROM it lists,
   and the core guesses the others from their code. *)
let plug_cartridge m ~rom_db bytes =
  let mapper, source =
    match rom_db with
    | None -> None, Guess No_database
    | Some db ->
      (match Rom_db.find db bytes with
       | Some (Rom_db.Mapper mapper) -> Some mapper, Database
       | Some (Rom_db.Not_emulated name) -> None, Guess (Not_emulated name)
       | Some Rom_db.Untyped -> None, Guess Listed_without_type
       | None -> None, Guess Not_listed)
  in
  Msx.load_cartridge ?mapper m bytes;
  { mapper = Msx.mapper_name (Msx.cart_mapper m); source }
;;

let load_cart = function
  | None -> Ok None
  | Some path ->
    if Sys.file_exists path then
      let* bytes = read_file_result path in
      Ok (Some (path, bytes))
    else
      (* [resolve_cart] hands over a path only after it was a regular file
         inside the inventory, so a path that is missing here names nothing:
         the caller named a cartridge and can fix it by naming another.
         [Unreadable] is left for the branch above -- there, and gone. *)
      Error
        (Invalid_request
           (Printf.sprintf
              "cartridge %s is no longer in the inventory (resolved to %s)"
              (Filename.basename path) path))
;;

let load_disk = function
  | None -> Ok None
  | Some path ->
    if Sys.file_exists path then
      let* bytes = read_file_result path in
      Ok (Some (path, bytes))
    else
      Error
        (Invalid_request
           (Printf.sprintf
              "disk %s is no longer in the inventory (resolved to %s)"
              (Filename.basename path) path))
;;

let media_json media =
  `List (List.map (fun (id, bytes) -> `Assoc
    ["id", `String id; "sha256", `String (Agent_core_sha256.hex bytes);
     "bytes", `String (Base64.encode_string bytes)]) media)
;;

type medium =
  | Cartridge of string
  | Disk of string

let same_medium one other =
  match one, other with
  | Cartridge one, Cartridge other | Disk one, Disk other -> String.equal one other
  | Cartridge _, Disk _ | Disk _, Cartridge _ -> false
;;

type transition = {
  before : medium option;
  after : medium option;
}

type loaded = {
  observation : observation;
  transition : transition;
  cartridge_mapper : cartridge_mapper option;
}

(* [load] empties the slot when a disk is in the drive, so the drive is asked
   first and the two never both answer. *)
let medium_of (st : machine option) =
  match st with
  | None -> None
  | Some st ->
    (match st.disk, st.cart with
     | Some name, _ -> Some (Disk name)
     | None, Some name -> Some (Cartridge name)
     | None, None -> None)
;;

(* A new machine starts a new ledger: create its directory and truncate the
   file. Both fail at the open, before the ledger changes, and the previous
   machine is still installed, so a failure here is a refusal. *)
let fresh_ledger ledger_dir =
  let ledger_path = Filename.concat ledger_dir "ledger.jsonl" in
  try
    mkdir_p ledger_dir;
    Out_channel.with_open_bin ledger_path (fun _ -> ());
    Ok ledger_path
  with Sys_error message -> Error (Unreadable message)
;;

(* The YM2413 makes one sample per [Msx_audio.opll_cycles] T-states of the
   Z80's clock, 49716 a second to the nearest hertz. The output takes that
   rate. *)
let sound_rate =
  (Msx_audio.clock_hz + (Msx_audio.opll_cycles / 2)) / Msx_audio.opll_cycles

(* The core makes no sound until asked and Msx.restore returns a machine with
   sound off, so sound starts where a machine is made: a load, a restore and
   a disk change, which goes on as a restored copy. The core's grid counts
   from T-state 0 but the core publishes no T-state, so a recording names
   where it began by the frames the machine had completed; its sample 0 is
   the first on that grid that nothing before that moment reaches through the
   core's filter and mean, some 24 milliseconds later. Taking samples never
   changes the machine's path. *)
let start_sound m =
  Msx.start_audio m ~rate:sound_rate;
  let origin = Msx.frame_number m in
  Machine_pcm.create ~clip:(fun ~first_sample ~pcm ->
    { origin; first_sample; rate = sound_rate; pcm })
;;

(* The most samples one observation can carry, from the worker's reply limit.
   [None] keeps every waiting sample. *)
let sound_keep : int option Atomic.t = Atomic.make None
let install_sound_keep keep = Atomic.set sound_keep keep

let record_sound m recorder =
  match Msx.take_audio m with
  | Some pcm -> Machine_pcm.record recorder ~keep:(Atomic.get sound_keep) pcm
  | None -> invalid_arg "Msx_lane: a machine's sound starts when the machine is made"
;;

let seal_sound = Machine_pcm.seal

(* An FM-PAC with blank SRAM, from bytes [read_fmpac] already had the core
   accept. Each load gets its own: the core shares the cartridge with the
   machine it is plugged into. *)
let fmpac_cartridge rom =
  match Fmpac.create (Bytes.of_string rom) with
  | Ok cartridge -> cartridge
  | Error message ->
    invalid_arg ("Msx_lane: read_fmpac accepted an FM-PAC ROM the core refuses: " ^ message)
;;

(* The machine installs from a BIOS (three or four ROMs, or none for a bare
   machine), at most one image in slot 2 or the drive, and what
   [plug_sound_cartridge] plugs in a slot that image leaves free. A disk wins
   over a cartridge in the old call shape; the image type carries only one, so
   that rule is gone. *)
let install ~ledger_dir ~roms ~plug_sound_cartridge ~rom_db ~cart_path ~disk_path =
  locked (fun () ->
    (* Read under the lock the load commits under: two loads that serialise
       here see the machine each one replaced, not the one both started
       from. *)
    let before = medium_of !state in
    match load_cart cart_path, load_disk disk_path with
    | Error e, _ | _, Error e -> Error e
    | Ok cart, Ok disk ->
      let m = Msx.create ~machine:{ Msx.ram_kb = 512; vram_kb = 128; roms } in
      (* Plugged at power-on, as openMSX plugs an extension, so the C-BIOS
         slot scan finds an FM-BIOS during the boot. *)
      plug_sound_cartridge m;
      (* Before the boot runs, so the first clip holds the boot's sound. *)
      let sound = start_sound m in
      (* A disk wins over a cartridge: the image boots through the warm-up
         replay, which wants no interface ROM showing -- a C-BIOS boot that
         finds it re-enters the sector boot every cycle. *)
      let boot_result =
        match disk with
        | Some (_, bytes) ->
          Msx.load_disk ~interface_rom:false m bytes;
          Msx.step m ~frames:disk_boot_frames;
          (match Msx.boot_disk m with
           | Ok () -> Ok (disk_boot_frames + boot_frames, None)
           | Error message -> Error (Invalid_request ("disk boot failed: " ^ message)))
        | None ->
          Ok (boot_frames, Option.map (fun (_, bytes) -> plug_cartridge m ~rom_db bytes) cart)
      in
      match boot_result with
      | Error e -> Error e
      | Ok (pre_frames, cartridge_mapper) ->
        Msx.step m ~frames:boot_frames;
        record_sound m sound;
        match fresh_ledger ledger_dir with
        | Error e -> Error e
        | Ok ledger_path ->
        let st =
          { m
          ; incarnation = fresh_incarnation ()
          ; pixels = None
          ; frame = pre_frames
          ; cart =
              (if Option.is_some disk then None
               else Option.map (fun (path, _) -> Filename.basename path) cart)
          ; disk = Option.map (fun (path, _) -> Filename.basename path) disk
          ; disk_id = Option.map (fun (_, bytes) -> Agent_core_sha256.hex bytes) disk
          ; media = []
          ; ledger_path
          ; entries = []
          ; input_count = 0
          ; sound
          }
        in
        state := Some st;
        mark_change ();
        Ok { observation = observe st
           ; transition = { before; after = medium_of (Some st) }
           ; cartridge_mapper })
;;

let image_name = function Cartridge_file path | Disk_file path -> Filename.basename path

let bios_missing_message image =
  Printf.sprintf
    "no C-BIOS is available, so %s cannot boot: it needs %s"
    (image_name image)
    (String.concat ", " (List.map bios_file_name required_bios_files))
;;

let fmpac_missing_message image =
  Printf.sprintf
    "%s cannot boot with the FM-PAC: the BIOS folder has no %s, the FM-PAC's own BIOS image"
    (image_name image) (bios_file_name Fmpac_rom_file)
;;

let slot2_taken_message ~cartridge path =
  Printf.sprintf
    "the sound cartridge %s goes in slot 2, where the cartridge %s goes: it can only be \
     plugged in beside a disk"
    (sound_cartridge_to_string (Beside_a_disk cartridge))
    (Filename.basename path)
;;

let load ~ledger_dir ~bios ~rom_db ~image ~sound_cartridge =
  let* () = require_activity () in
  match bios with
  | Absent -> Error (Dependency_unavailable (bios_missing_message image))
  | Present { main; logo; sub; music; fmpac } ->
    (* Msx.create builds MSX-MUSIC in: ports 0x7C/0x7D reach its YM2413 with
       or without the ROM, and a fourth ROM sits at slot 3-1 page 1. *)
    let roms =
      match music with
      | Music_rom rom -> [ main; logo; sub; rom ]
      | No_music_rom -> [ main; logo; sub ]
    in
    (* A game cartridge takes slot 2, and a disk leaves it free: its interface
       sits in slot 3-3. Slot 1 is free beside either. *)
    let* plug_sound_cartridge =
      match sound_cartridge with
      | None -> Ok ignore
      | Some Fm_pac ->
        (match fmpac with
         | Fmpac_rom rom -> Ok (fun m -> Msx.insert_fmpac m (fmpac_cartridge rom))
         | No_fmpac_rom -> Error (Dependency_unavailable (fmpac_missing_message image)))
      | Some (Beside_a_disk cartridge) ->
        (match image with
         | Disk_file _ ->
           let mapper = mapper_of_slot2_sound_cartridge cartridge in
           Ok (fun m -> Msx.load_cartridge ~mapper m "")
         | Cartridge_file path -> Error (Invalid_request (slot2_taken_message ~cartridge path)))
    in
    let install = install ~ledger_dir ~roms ~plug_sound_cartridge ~rom_db in
    (match image with
     | Cartridge_file path -> install ~cart_path:(Some path) ~disk_path:None
     | Disk_file path -> install ~cart_path:None ~disk_path:(Some path))
;;

module For_testing = struct
  let load_bare_machine ~ledger_dir =
    let* () = require_activity () in
    install ~ledger_dir ~roms:[] ~plug_sound_cartridge:ignore ~rom_db:None ~cart_path:None
      ~disk_path:None
  ;;
end

let eject () =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some _ ->
      state := None;
      mark_change ();
      Ok ())
;;

let screen () = with_machine (fun st -> Ok (observe st))

let out_of_range ~what n =
  Printf.sprintf "%s must be 1..%d, got %d" what max_frames_per_call n
;;

let check_frames ~what n =
  if n < 1 || n > max_frames_per_call then Error (Invalid_request (out_of_range ~what n))
  else Ok ()
;;

(* The only place frames run on the installed machine. [Running] is published
   before mutation; [with_machine] raises the mark and publishes Stable after
   all frames finish or an exception leaves. A call refused before this point
   leaves the mark alone. [st] is [!state]'s machine, from [with_machine]. *)
let advance st n =
  publish_running ();
  (* Invalidate before mutating even if stepping raises after partial progress. *)
  st.pixels <- None;
  Msx.step st.m ~frames:n;
  st.frame <- st.frame + n;
  (* The samples join the recorder before [with_machine] or [step_frame]
     moves the count, so the clip sealed at the new count holds them. Frames
     that raise leave their samples in the core, and the next run takes
     them. *)
  record_sound st.m st.sound
;;

let step ~frames =
  let* () = require_activity () in
  with_machine (fun st ->
    match check_frames ~what:"frames" frames with
    | Error e -> Error e
    | Ok () ->
      advance st frames;
      Ok (observe st))
;;

let step_until_change ~(config : Screen_change.config) ~max_frames =
  let* () = require_activity () in
  let* () = check_frames ~what:"max_frames" max_frames in
  let* () = check_frames ~what:"sample_interval_frames" config.sample_interval_frames in
  let* () = check_frames ~what:"stable_samples" config.stable_samples in
  if config.cell_threshold < 0 || config.cell_threshold > Screen_change.max_cells then
    Error (Invalid_request (Printf.sprintf "cell_threshold must be 0..%d, got %d"
      Screen_change.max_cells config.cell_threshold))
  else
    with_machine (fun st ->
      let rec run state =
        let r = Screen_change.report state in
        if r.stable || r.frames_run = max_frames then Ok (observe st, r)
        else begin
          let frames = min config.sample_interval_frames (max_frames - r.frames_run) in
          advance st frames;
          match sample_screen st with
          | Error reason ->
            Error (Effect_unknown (Printf.sprintf "%s after %d frames"
              reason (r.frames_run + frames)))
          | Ok sample -> run (Screen_change.feed state ~frames sample)
        end
      in
      match sample_screen st with
      | Error reason -> Error (Unreadable reason)
      | Ok start -> run (Screen_change.initial config start))
;;

(* One deed of a press, as the proved rules list them
   (proofs/msx_play/MsxPlayLaws.v). *)
let do_deed st ~who = function
  | Play.Press k ->
    (* See Msx.set_key: [press] asked every key for its place, so this edge cannot miss. *)
    ignore (Msx.set_key st.m k ~pressed:true : bool);
    append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = true }
  | Play.Release k ->
    (* See Msx.set_key: the key went down before, so its release cannot miss. *)
    ignore (Msx.set_key st.m k ~pressed:false : bool);
    append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = false }
  | Play.Run frames -> advance st frames
;;

let why_not_pressed ~hold_frames ~step_frames = function
  | Play.No_keys -> "keys must name at least one key"
  | Play.Hold_out_of_range -> out_of_range ~what:"hold_frames" hold_frames
  | Play.Frames_out_of_range -> out_of_range ~what:"frames" step_frames
  | Play.Held_longer_than_the_call ->
    Printf.sprintf "hold_frames (%d) cannot exceed frames (%d)" hold_frames step_frames
  | Play.No_such_key k ->
    Printf.sprintf "the keyboard matrix has no key for %S" (key_to_string k)
;;

(* Keys go down only inside a press. When recording an edge raises, the keys
   still go up before the exception leaves: a key left held would be in the
   next checkpoint, and the next refusal that releases its own keys would
   release this one too while reporting that nothing changed. The body runs no
   Eio operation, so nothing can cancel it between the press and this release. *)
let releasing_on_raise st keys body =
  match body () with
  | result -> result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Releasing a key that is already up changes nothing. *)
    (* See Msx.set_key: [press] asked every key for its place, so no release can miss. *)
    List.iter (fun k -> ignore (Msx.set_key st.m k ~pressed:false : bool)) keys;
    Printexc.raise_with_backtrace exn backtrace
;;

(* An edge the ledger file would not take (ENOSPC, EIO, a replaced path). The
   call may already have run frames and written earlier edges, so the effect
   is unknown rather than refused: the ledger can then hold a key-down with no
   key-up. The keys are already released when this runs. *)
let ledger_write_failed detail =
  Error (Effect_unknown ("input ledger write failed after the press began: " ^ detail))
;;

let recording_ledger body =
  try body () with
  | Sys_error message -> ledger_write_failed message
  | Unix.Unix_error (error, fn, arg) ->
    ledger_write_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))
;;

let press ~who ~keys ~hold_frames ~step_frames ~sequence =
  let* () = require_activity () in
  with_machine (fun st ->
    (* Releasing a key that is up changes nothing and says whether the machine
       has it (Msx.set_key). *)
    let has_a_place k = Msx.set_key st.m k ~pressed:false in
    match Play.press max_frames_per_call sequence hold_frames step_frames has_a_place keys with
    | Play.Refused why -> Error (Invalid_request (why_not_pressed ~hold_frames ~step_frames why))
    | Play.Do_all deeds ->
      recording_ledger (fun () ->
        releasing_on_raise st keys (fun () ->
          List.iter (do_deed st ~who) deeds;
          Ok (observe st))))
;;

let ledger () =
  locked (fun () ->
    match !state with
    | None -> []
    | Some st -> List.rev st.entries)
;;

type frame = {
  number : int;
  width : int;
  height : int;
  rgb : string;
  mode : Msx.display_mode;
  cartridge : string option;
  disk : string option;
}

let frame_of (st : machine) =
      let width, height, rgb = rendered_pixels st in
        { number = st.frame
        ; width
        ; height
        ; rgb
        ; mode = Msx.display_mode st.m
        ; cartridge = st.cart
        ; disk = st.disk
        }
;;

let frame () = locked (fun () -> Option.map frame_of !state)
;;

let step_frame ~frames =
  let* () = require_activity () in
  with_machine (fun st ->
    match check_frames ~what:"frames" frames with
    | Error _ as error -> error
    | Ok () ->
        advance st frames;
        (* Close the run here, not in [with_machine]'s finally, so the mark
           returned with these pixels is the one a spectator reads next.
           The publication is then [Stable], and the finally leaves it. *)
        mark_change ();
        let mark = Machine_live_publication.mark changes ~incarnation:st.incarnation in
        Ok (frame_of st, List.rev st.entries, mark))
;;

let capture () = with_machine (fun st -> Ok (observe st, frame_of st))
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
    Ok { incarnation = st.incarnation; observation = observe st;
         frame = frame_of st; input_count = st.input_count;
         input_ledger = st.entries })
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
      let mark = Machine_live_publication.mark changes ~incarnation:st.incarnation in
      (match since with
       | Some seen when seen.count = mark.count
                        && String.equal seen.incarnation mark.incarnation -> Unchanged mark
       | Some _ | None -> Changed (mark, frame_of st)))
;;

(* An observation: the mark, the pixels and the sound of the same machine
   state, under one lock hold. Reading seals the samples waiting since the
   last observation into the mark's clip. *)
let live_with_sound () =
  locked (fun () ->
    match !state with
    | None -> None
    | Some st ->
      let mark = Machine_live_publication.mark changes ~incarnation:st.incarnation in
      Some (mark, frame_of st, seal_sound st.sound ~count:mark.count))
;;

let sound_samples clip = Machine_pcm.samples clip.pcm

let sound_wav clip =
  Machine_pcm.wav ~header:Msx.wav_header ~rate:clip.rate clip.pcm
;;

(* --- RAM 인트로스펙션 — 상태 센서 ---------------------------------------
   화면 판독은 "인간의 눈"으로 상태를 다시 읽는 비싼 우회다. 게임의 진실은
   메모리에 있고, 코어는 그 전체를 이미 들고 있다. peek은 논리 주소의 바이트를
   hex로 읽으며 내부 64K 스냅샷을 갱신하고, ram_diff는 직전 peek 이후 달라진
   바이트를 변화 구간으로 돌려준다 — "이 조작이 무엇을 바꿨나"를 큰 덤프 없이
   파악한다. 읽기만 한다: 쓰기는 치트 계약 위반이다. *)

let peek_max_bytes = 256
let ram_diff_max_runs = 64
let address_space = 0x10000

(* A logical address is 16 bits. The type holds only values in that range, so
   [address + length] cannot wrap and the 64K snapshot cannot be indexed out
   of bounds. *)
module Address = struct
  type t = int

  let max_value = address_space - 1
  let to_int address = address

  (* Four lowercase hex digits, the spelling [parse] reads back. *)
  let to_hex address = Printf.sprintf "%04x" address

  let hex_digit_value = function
    | '0' .. '9' as c -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' as c -> Some (Char.code c - Char.code 'a' + 10)
    | _ -> None
  ;;

  (* Hex only, as memory is talked about and as the DOS lane reads it: an
     optional "0x", then hex digits, so "4096" is 0x4096. The value is bounded
     while it is read, so no spelling can wrap an int. *)
  let parse input =
    let text = String.lowercase_ascii (String.trim input) in
    let digits =
      if String.starts_with ~prefix:"0x" text then String.sub text 2 (String.length text - 2)
      else text
    in
    let not_hex () =
      Error
        (Printf.sprintf
           "address %S is not hex: write hex digits with or without 0x (e000, 0xE000); \
            digits alone are hex too, so 4096 is 0x4096"
           input)
    in
    let rec accumulate value i =
      if i = String.length digits then Ok value
      else
        match hex_digit_value digits.[i] with
        | None -> not_hex ()
        | Some digit ->
          let value = (value * 16) + digit in
          if value > max_value then
            Error (Printf.sprintf "address %S is outside 0x0000-0xFFFF" input)
          else accumulate value (i + 1)
    in
    if digits = "" then not_hex () else accumulate 0 0
  ;;
end

(* 스냅샷은 머신이 아니라 레인이 든다: peek을 부른 시점의 세계 그 자체가
   기준이고, 머신 교체(load/restore) 후의 diff도 "달라졌다"로 옳다. *)
let last_peek : Bytes.t option ref = ref None

type ram_change = { address : Address.t; length : int; from_hex : string; to_hex : string }

let hex_pairs bytes lo hi =
  String.concat ""
    (List.init (hi - lo) (fun i -> Printf.sprintf "%02x" (Char.code (Bytes.get bytes (lo + i)))))
;;

(* The 64K the Z80 sees. [Msx.mem_read] reads as the Z80 does, side
   effects included: a read of 0x98E0-0x98FF writes a Konami SCC
   cartridge's deformation register (ocaml-msx #174), and the disk
   interface's registers answer reads too. A peek must leave the machine as
   it was, so it reads a copy restored from the machine's own save state.
   A core read without the Z80's side effects would let it read the
   machine itself. *)
let memory_of st =
  match Msx.restore ~state:(Msx.serialize st.m) with
  | Error message -> Error (Unreadable ("cannot copy the machine to read its memory: " ^ message))
  | Ok copy ->
    let snap = Bytes.create address_space in
    for a = 0 to address_space - 1 do
      Bytes.set snap a (Char.chr (Msx.mem_read copy a))
    done;
    Ok snap
;;

let peek ~address ~length =
  let address = Address.to_int address in
  if length < 1 || length > peek_max_bytes || address + length > address_space then
    Error
      (Invalid_request
         (Printf.sprintf "peek needs 1..%d bytes inside 0x0000-0xFFFF, got %d bytes at %d"
            peek_max_bytes length address))
  else
    with_machine (fun st ->
      let* snap = memory_of st in
      last_peek := Some snap;
      Ok (hex_pairs snap address (address + length)))
;;

type ram_diff = { changes : ram_change list; truncated : bool; changed_bytes : int }

let ram_diff () =
  match !last_peek with
  | None -> Error (Invalid_request "no snapshot yet: call masc_msx_peek first")
  | Some snap ->
    with_machine (fun st ->
      let* now = memory_of st in
      let rec go a changes total =
        if a >= address_space || List.length changes >= ram_diff_max_runs then
          { changes = List.rev changes
          ; truncated = a < address_space
          ; changed_bytes = total }
        else if Char.equal (Bytes.get snap a) (Bytes.get now a) then go (a + 1) changes total
        else begin
          (* 하나의 변화 구간: 연속해서 달라진 바이트를 묶는다. *)
          let rec run b =
            if b >= address_space || Char.equal (Bytes.get snap b) (Bytes.get now b) then b
            else run (b + 1)
          in
          let hi = run a in
          let change =
            { address = a
            ; length = hi - a
            ; from_hex = hex_pairs snap a hi
            ; to_hex = hex_pairs now a hi
            }
          in
          go hi (change :: changes) (total + (hi - a))
        end
      in
      Ok (go 0 [] 0))
;;

let rec mkdir_checkpoint_directory dir =
  if not (Sys.file_exists dir) then begin
    mkdir_checkpoint_directory (Filename.dirname dir);
    Unix.mkdir dir 0o755;
    Directory_fsync.run (Filename.dirname dir)
  end

(* The write is the canonical strict staged replacement (Fs_compat): a temp
   file next to the target, payload and parent-directory fsync, cancellation
   re-raised after cleanup. This lane maps the failure stage onto its own
   error taxonomy — a failure before the rename leaves the previous
   checkpoint readable ([Unreadable]); one after it leaves the directory in
   an unknown state ([Effect_unknown]). *)
let atomic_write path contents =
  match mkdir_checkpoint_directory (Filename.dirname path) with
  | () ->
    (match Fs_compat.save_file_atomic_strict_staged path contents with
     | Ok () -> Ok ()
     | Error { stage = Before_rename; exception_; _ } ->
       Error (Unreadable (Printexc.to_string exception_))
     | Error { stage = After_rename; exception_; _ } ->
       Error (Effect_unknown (Printexc.to_string exception_)))
  | exception Sys_error message -> Error (Unreadable message)
;;

let checkpoint_json (st : machine) =
  let named = function None -> `Null | Some name -> `String name in
  `Assoc
    [ "version", `Int 1
    ; "core_sha", `String Msx_core_identity.source_digest
    ; "machine", `String (Base64.encode_string (Msx.serialize st.m))
    ; "cartridge", named st.cart
    ; "disk", named st.disk
    ; "disk_id", named st.disk_id
    ; "media", media_json st.media
    ; "ledger", `List (List.map entry_json (List.rev st.entries))
    ]
;;

type checkpoint_effect = {
  observation : observation;
  mark : change_mark;
  checkpoint_sha256 : string;
  transition : transition;
}

(* The slot a disk change writes the outgoing machine to: the one name this
   machine writes itself. *)
let disk_change_backup_slot =
  match Machine_checkpoint.slot_of_string "before-disk-change" with
  | Ok slot -> slot
  | Error message -> failwith message
;;

let own_slots = [ disk_change_backup_slot ]
let callers_own slot = Machine_checkpoint.callers_own ~own:own_slots slot

let save ~path ~cap =
  locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st ->
      let room =
        Machine_checkpoint.room cap ~there:(Sys.file_exists path) ~dir:(Filename.dirname path)
          ~suffix:(Filename.extension path) ~own:own_slots
        |> Result.map_error (fun no_room -> No_room no_room)
      in
      let* () = room in
      try
        let contents = Yojson.Safe.to_string (checkpoint_json st) in
        let checkpoint_sha256 = Agent_core_sha256.hex contents in
        let* () = atomic_write path contents in
        let medium = medium_of !state in
        Ok { observation = observe st;
             mark = Machine_live_publication.mark changes ~incarnation:st.incarnation;
             checkpoint_sha256;
             transition = { before = medium; after = medium } }
      with
      | Sys_error message -> Error (Unreadable message)
      | Unix.Unix_error (error, operation, path) ->
          Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error)))
;;

let delete ~dir ~suffix ~slot = locked (fun () -> Machine_checkpoint.remove ~dir ~suffix slot)

let decode_checkpoint json =
  let open Yojson.Safe.Util in
  let invalid message = Error (Invalid_request ("invalid MSX checkpoint: " ^ message)) in
  let named = function `Null -> None | `String s -> Some s
    | value -> raise (Type_error ("expected media name or null", value)) in
  try
    if member "version" json <> `Int 1 then invalid "unsupported version"
    else
      match Base64.decode (member "machine" json |> to_string) with
      | Error (`Msg message) -> invalid message
      | Ok bytes -> (
        match Msx.restore ~state:bytes with
        | Error message -> invalid message
        | Ok m ->
          let cart = named (member "cartridge" json) and disk = named (member "disk" json) in
          let disk_id = named (member "disk_id" json) in
          let valid_id id = String.length id = 64 && String.for_all (function
            | '0'..'9' | 'a'..'f' -> true | _ -> false) id in
          let media = member "media" json |> to_list |> List.map (fun item ->
            let id = member "id" item |> to_string in
            let hash = member "sha256" item |> to_string in
            let encoded = member "bytes" item |> to_string in
            match Base64.decode encoded with
            | Error (`Msg message) -> raise (Type_error (message, item))
            | Ok bytes ->
              if not (valid_id id) || Agent_core_sha256.hex bytes <> hash then
                raise (Type_error ("invalid saved disk identity or checksum", item));
              id, bytes) in
          if List.length (List.sort_uniq String.compare (List.map fst media)) <> List.length media then
            raise (Type_error ("duplicate saved disk identity", json));
          if (Option.is_some disk <> Option.is_some disk_id)
             || not (Option.fold ~none:true ~some:valid_id disk_id) then
            raise (Type_error ("saved disk has no valid original identity", json));
          let frame = Msx.frame_number m in
          let entries = member "ledger" json |> to_list |> List.map (fun e ->
            let at_frame = member "frame" e |> to_int in
            let who = member "who" e |> to_string in
            let key_name = member "key" e |> to_string in
            let down = match member "edge" e with
              | `String "down" -> true | `String "up" -> false
              | value -> raise (Type_error ("expected down or up edge", value)) in
            {at_frame; who; key_name; down}) in
          let rec valid_edges previous = function
            | [] -> true
            | e :: rest -> e.at_frame >= previous && e.at_frame <= frame
                && Result.is_ok (key_of_string e.key_name) && valid_edges e.at_frame rest in
          if not (valid_edges 0 entries) then invalid "ledger does not match saved frame"
          else Ok (m, frame, cart, disk, disk_id, media, entries))
  with Type_error (message, _) -> invalid message
;;

let restore ~path ~ledger_dir =
  let* () = require_activity () in
  (* A slot that was never saved is the caller naming one that does not
     exist, which is an argument problem and refusable. Reaching the read
     first turned it into [Unreadable], and the tool answered with a runtime
     failure -- the caller cannot tell from that whether the machine changed.
     [Unreadable] keeps its meaning: a file that is there and will not read. *)
  if not (Sys.file_exists path)
  then Error (Invalid_request ("no MSX checkpoint at " ^ path))
  else
  let decoded =
    try
      let contents = read_file path in
      let checkpoint_sha256 = Agent_core_sha256.hex contents in
      Result.map (fun decoded -> decoded, checkpoint_sha256)
        (decode_checkpoint (Yojson.Safe.from_string contents))
    with
    | Sys_error message -> Error (Unreadable message)
    | Yojson.Json_error message -> Error (Invalid_request ("invalid MSX checkpoint JSON: " ^ message)) in
  match decoded with
  | Error e -> Error e
  | Ok ((m, frame, cart, disk, disk_id, media, entries), checkpoint_sha256) ->
    locked (fun () ->
      let ledger_path = Filename.concat ledger_dir "ledger.jsonl" in
      try
        let ledger_bytes = String.concat "" (List.map (fun e -> Yojson.Safe.to_string (entry_json e) ^ "\n") entries) in
        let* () = atomic_write ledger_path ledger_bytes in
        let st = {m; incarnation = fresh_incarnation (); pixels = None; frame;
                  cart; disk; disk_id; media; ledger_path; entries = List.rev entries;
                  input_count = List.length entries; sound = start_sound m} in
        let before = medium_of !state in
        state := Some st;
        mark_change ();
        Ok { observation = observe st;
             mark = Machine_live_publication.mark changes ~incarnation:st.incarnation;
             checkpoint_sha256;
             transition = { before; after = medium_of !state } }
      with
      | Sys_error message -> Error (Unreadable message)
      | Unix.Unix_error (error, operation, path) ->
          Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error)))
;;

let change_disk ~path ~backup_path =
  let* () = require_activity () in
  try
    let original = read_file path in
    let target_id = Agent_core_sha256.hex original in
    with_machine (fun st ->
      let in_the_drive =
        match st.disk_id, Msx.disk_image st.m with
        | Some inside, Some written -> Some { Play.inside; written; shelf = st.media }
        | (Some _ | None), (Some _ | None) -> None
      in
      match Play.change String.equal target_id original in_the_drive with
      | None -> Error (Invalid_request "load a disk game before changing disks")
      | Some (image, and_then) -> (
        match Msx.restore ~state:(Msx.serialize st.m) with
        | Error message -> Error (Unreadable ("cannot checkpoint current machine: " ^ message))
        | Ok copy -> (
          match Msx.change_disk copy image with
          | Error message -> Error (Invalid_request message)
          | Ok () ->
            let rec go_on st = function
              | [] -> Ok (observe st)
              | Play.Back_up :: rest ->
                let* () = atomic_write backup_path (Yojson.Safe.to_string (checkpoint_json st)) in
                go_on st rest
              | Play.Go_on_with (m, (now : (string, string) Play.disks)) :: rest ->
                (* The copy's sound is off (Msx.restore), so its recording starts
                   at this frame. Samples still waiting for an observation go:
                   they and the copy's samples cannot share one clip's range. *)
                let next =
                  { st with m; pixels = None; disk = Some (Filename.basename path)
                  ; disk_id = Some now.inside; media = now.shelf; sound = start_sound m }
                in
                state := Some next;
                mark_change ();
                go_on next rest
            in
            go_on st (and_then copy))))
  with
  | Sys_error message -> Error (Unreadable message)
  | Unix.Unix_error (error, operation, path) ->
      Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
;;

(* The digest ocaml-msx reports for the sources at OCAML_MSX_SHA in
   scripts/opam-pin-external-deps.sh. Bump the two together: CI links the
   pinned core, and test_msx_tools checks that the linked digest equals this
   one, so a SHA bumped alone turns that test red with the new digest in its
   message. Read the digest of a commit from its build:
   _build/default/lib/identity/msx_core_identity.ml. The digest covers only
   lib/ top-level (dune plus *.ml/*.mli, by base name), so an additive-only
   core change in a subdirectory keeps the value. *)
let pinned_core_source_digest = "96f477a30055eaa323db6d555015b384"

(* The Git commit [scripts/opam-pin-external-deps.sh] pins as OCAML_MSX_SHA.
   This is the build-time identity of the core a pinned build links, recorded
   so a vendor/pin build — which has no [.git] for [Msx_core_identity] to ask —
   still names the exact commit. Bump together with the script and with
   [pinned_core_source_digest]; nothing checks that this constant matches the
   script. *)
let pinned_core_commit = "878c67188515e6656b5873866ebccd13593d01de"

(* The exact commit of the linked core, when this build can establish it:
   the pinned commit when the running core's digest matches the pin, else
   the core's own recorded commit; [None] when neither is known. *)
let linked_core_commit =
  if String.equal Msx_core_identity.source_digest pinned_core_source_digest
  then Some pinned_core_commit
  else Msx_core_identity.source_commit

type core = {
  source_commit : string option;
  source_digest : string;
  pinned_source_digest : string;
  matches_pin : bool;
  pinned_commit : string;
  linked_commit : string option;
}
[@@deriving yojson]

let core =
  { source_commit = Msx_core_identity.source_commit
  ; source_digest = Msx_core_identity.source_digest
  ; pinned_source_digest = pinned_core_source_digest
  ; matches_pin = String.equal Msx_core_identity.source_digest pinned_core_source_digest
  ; pinned_commit = pinned_core_commit
  ; linked_commit = linked_core_commit
  }

type checkpoint_info = {
  exists : bool;
  version : int;
  mtime_unix : float option;
  mtime_utc : string option;
  core_sha : string option;
  cartridge : string option;
  disk : string option;
  ledger_entries : int;
  byte_length : int;
  sha256 : string;
}

let checkpoint_info ~path =
  (* Inspection stays available when execution is disabled, so this is the
     one call in the lane without [require_activity]: it reads a file the
     caller names and touches no machine state. *)
  if not (Sys.file_exists path)
  then Error (Invalid_request ("no MSX checkpoint at " ^ path))
  else
    let contents =
      try Ok (read_file path) with
      | Sys_error message -> Error (Unreadable message) in
    match contents with
    | Error e -> Error e
    | Ok contents ->
      let byte_length = String.length contents in
      let sha256 = Agent_core_sha256.hex contents in
      let json =
        try Ok (Yojson.Safe.from_string contents) with
        | Yojson.Json_error message ->
          Error (Invalid_request ("invalid MSX checkpoint JSON: " ^ message)) in
      match json with
      | Error e -> Error e
    | Ok json ->
      let invalid message = Error (Invalid_request ("invalid MSX checkpoint: " ^ message)) in
      let fields =
        match json with
        | `Assoc fields -> Ok fields
        | _ -> invalid "the envelope must be a JSON object" in
      let open Result.Syntax in
      let* fields = fields in
      let find name = List.assoc_opt name fields in
      let required_int name =
        match find name with
        | Some (`Int value) -> Ok value
        | Some _ -> invalid (name ^ " must be an integer")
        | None -> invalid (name ^ " is required") in
      let required_string name =
        match find name with
        | Some (`String value) when value <> "" -> Ok value
        | Some (`String _) -> invalid (name ^ " must not be empty")
        | Some _ -> invalid (name ^ " must be a string")
        | None -> invalid (name ^ " is required") in
      let required_list name =
        match find name with
        | Some (`List values) -> Ok values
        | Some _ -> invalid (name ^ " must be an array")
        | None -> invalid (name ^ " is required") in
      let valid_ledger_entry = function
        | `Assoc entry ->
          (match List.assoc_opt "frame" entry, List.assoc_opt "who" entry,
                 List.assoc_opt "key" entry, List.assoc_opt "edge" entry with
           | Some (`Int frame), Some (`String who), Some (`String key),
             Some (`String ("down" | "up")) ->
             frame >= 0 && who <> "" && key <> ""
           | _ -> false)
        | _ -> false in
      let optional_string name =
        match find name with
        | None | Some `Null -> Ok None
        | Some (`String value) when value <> "" -> Ok (Some value)
        | Some (`String _) -> invalid (name ^ " must not be empty")
        | Some _ -> invalid (name ^ " must be a string or null") in
      let* version = required_int "version" in
      let* machine = required_string "machine" in
      let* ledger = required_list "ledger" in
      let machine_is_encoded =
        match Base64.decode machine with
        | Ok bytes -> bytes <> ""
        | Error _ -> false in
      if not machine_is_encoded
      then invalid "machine must be nonempty base64"
      else if not (List.for_all valid_ledger_entry ledger)
      then invalid "ledger contains a malformed entry"
      else if version <> 1
      then invalid (Printf.sprintf "unsupported version %d" version)
      else
        let* core_sha = optional_string "core_sha" in
        let* cartridge = optional_string "cartridge" in
        let* disk = optional_string "disk" in
        let mtime_unix, mtime_utc =
          match Unix.stat path with
          | exception _ -> None, None
          | stats ->
            Some stats.st_mtime, Some (Time_codec.rfc3339_of_unix stats.st_mtime) in
        Ok
          { exists = true
          ; version
          ; mtime_unix
          ; mtime_utc
          ; core_sha
          ; cartridge
          ; disk
          ; ledger_entries = List.length ledger
          ; byte_length
          ; sha256
          }
;;

type disk_export = {
  filename : string;
  byte_length : int;
  sha256 : string;
  source_disk : string option;
  frame : int;
}

let export_disk ~catalog_dir ~filename =
  let extension = Filename.extension filename in
  let stem = Filename.remove_extension filename in
  let valid_name = extension = ".dsk"
    && String.length stem >= 1 && String.length stem <= 64
    && String.for_all (function
      | 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' | '-' -> true
      | _ -> false) stem in
  let rec real_directories path =
    if (Unix.lstat path).Unix.st_kind <> Unix.S_DIR then
      Error (Invalid_request "disk catalog ancestors must be real directories")
    else let parent = Filename.dirname path in
      if parent = path then Ok () else real_directories parent in
  if not valid_name then
    Error (Invalid_request "filename must be 1..64 letters, digits, underscores or hyphens plus .dsk")
  else if Filename.is_relative catalog_dir then
    Error (Invalid_request "disk catalog must be absolute")
  else locked (fun () ->
    match !state with
    | None -> Error No_machine
    | Some st ->
      match Msx.disk_image st.m with
      | None -> Error (Invalid_request "no floppy is mounted")
      | Some bytes ->
        let receipt = {filename; byte_length = String.length bytes;
          sha256 = Agent_core_sha256.hex bytes; source_disk = st.disk; frame = st.frame} in
        (* Keep the cleanup outside the refusal handler. An exception after
           link has published the destination is an unknown outcome, not a
           claim that the operation left no effect. *)
        let prepared =
          try
            (* A fresh volume has no carts/ yet, and this export is what fills
               it. The directory is made here, before the ancestor check, so
               that check still sees every component as a real directory. *)
            if not (Sys.file_exists catalog_dir) then mkdir_checkpoint_directory catalog_dir;
            match real_directories catalog_dir with
            | Error _ as e -> e
            | Ok () -> Ok (Filename.open_temp_file ~temp_dir:catalog_dir ".msx-export-" ".tmp")
          with
          | Sys_error message -> Error (Unreadable message)
          | Unix.Unix_error (error, fn, arg) ->
            Error (Unreadable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))) in
        match prepared with
        | Error _ as e -> e
        | Ok (temporary, channel) ->
          Fun.protect
            ~finally:(fun () -> close_out_noerr channel; Sys.remove temporary)
            (fun () ->
              try
                output_string channel bytes;
                flush channel;
                Unix.fsync (Unix.descr_of_out_channel channel);
                close_out channel;
                Unix.link temporary (Filename.concat catalog_dir filename);
                Ok receipt
              with
              | Unix.Unix_error (Unix.EEXIST, _, _) ->
                Error (Invalid_request "export destination already exists; choose a new filename")
              | Sys_error message -> Error (Unreadable message)
              | Unix.Unix_error (error, fn, arg) ->
                Error (Unreadable (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error)))))
;;
