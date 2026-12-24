(** Which recordings a key plays, and with which settings.

    A SoundFont file holds recordings and tables that say which of them a key
    takes. The rules read the tables. They refuse a file that is cut short, that
    names something it does not have, or whose recordings are compressed. From a
    file they take, a key only gets recordings that lie inside it.

    [byte] gives a byte of the file, and nothing outside it. So the rules cannot
    look at anything else, and a file always gets the same answer.

    Numbers with a dot name sections of the SoundFont 2.04 specification.

    Design: docs/rfc/RFC-music-plays-through-a-player-of-our-own.md §4. *)

From Stdlib Require Import BinNat BinInt Nnat Znat String Ascii Bool List Lia.
Import ListNotations.
Open Scope N_scope.

(** ---- What the file says ---- *)

Inductive table :=
  | Sdta | Pdta | Smpl | Shdr
  | Inst | Ibag | Igen | Imod
  | Phdr | Pbag | Pgen | Pmod.

(** Why a file is refused. *)
Inductive refusal :=
  | Not_a_font
  | Too_large
  | Cut_short
  | Lacks (t : table)
  | Breaks (t : table)
  | Compressed.

Inductive answer (A : Type) :=
  | Takes (a : A)
  | Refuses (r : refusal).
Arguments Takes {A} a.
Arguments Refuses {A} r.

Definition and_then {A B} (a : answer A) (f : A -> answer B) : answer B :=
  match a with Takes a => f a | Refuses r => Refuses r end.
Notation "x <- a ;; b" := (and_then a (fun x => b))
  (at level 61, a at next level, right associativity).

Definition or_refuse {A} (r : refusal) (a : option A) : answer A :=
  match a with Some a => Takes a | None => Refuses r end.

(** A part of the file, from one byte up to another. *)
Record span := { from : N; till : N }.

(** A recording as the file describes it. Places are counted in samples. *)
Record header := {
  begins : N;
  ends : N;
  turns_from : N;
  turns_at : N;
  speed : N;
  root : N;
  tuning : Z;
  kind : N
}.

(** A controller that moves a setting by an amount (8.2). *)
Record mover := {
  source : N;
  target : N;
  amount : Z;
  scaled_by : N;
  transform : N
}.

(** Settings are kept as the file writes them, two bytes each. *)
Record zone := { settings : list (N * N); movers : list mover }.

(** What holds for all zones of an instrument or a preset, and each of them with
    the recording or the instrument that it names. *)
Record zones := { for_all : list zone; single : list (N * zone) }.

Record preset := { bank : N; program : N; parts : zones }.

Record font := {
  sound_at : N;
  sound_size : N;
  headers : list header;
  instruments : list zones;
  presets : list preset
}.

(** ---- Numbers ---- *)

(** What one byte and two bytes can say. *)
Definition byte_size : N := 256.
Definition word_size : N := 65536.

(** Two bytes, and one, as a number with a sign. *)
Definition half_word : N := 32768.
Definition half_byte : N := 128.
Definition signed (v : N) : Z :=
  if v <? half_word then Z.of_N v else (Z.of_N v - 65536)%Z.
Definition signed_byte (v : N) : Z :=
  if v <? half_byte then Z.of_N v else (Z.of_N v - 256)%Z.

(** 2^30. Files, places and rates are below it, and so everything that is computed
    from them fits into the 31 bits of a browser. The upper half of four bytes is
    then below 2^14. *)
Definition too_large : N := 1073741824.
Definition most_upper : N := 16384.

Definition name_of (s : string) : N * N :=
  match s with
  | String a (String b (String c (String d EmptyString))) =>
      (N_of_ascii a + byte_size * N_of_ascii b, N_of_ascii c + byte_size * N_of_ascii d)
  | _ => (0, 0)
  end.

Definition riff := Eval vm_compute in name_of "RIFF".
Definition sfbk := Eval vm_compute in name_of "sfbk".
Definition list_name := Eval vm_compute in name_of "LIST".
Definition sdta := Eval vm_compute in name_of "sdta".
Definition pdta := Eval vm_compute in name_of "pdta".
Definition smpl := Eval vm_compute in name_of "smpl".
Definition shdr := Eval vm_compute in name_of "shdr".
Definition inst := Eval vm_compute in name_of "inst".
Definition ibag := Eval vm_compute in name_of "ibag".
Definition igen := Eval vm_compute in name_of "igen".
Definition imod := Eval vm_compute in name_of "imod".
Definition phdr := Eval vm_compute in name_of "phdr".
Definition pbag := Eval vm_compute in name_of "pbag".
Definition pgen := Eval vm_compute in name_of "pgen".
Definition pmod := Eval vm_compute in name_of "pmod".

Definition written (t : table) : N * N :=
  match t with
  | Sdta => sdta | Pdta => pdta | Smpl => smpl | Shdr => shdr
  | Inst => inst | Ibag => ibag | Igen => igen | Imod => imod
  | Phdr => phdr | Pbag => pbag | Pgen => pgen | Pmod => pmod
  end.

(** ---- The numbers of the settings (8.1.2) ---- *)

Definition start_fine : N := 0.
Definition end_fine : N := 1.
Definition turn_from_fine : N := 2.
Definition turn_at_fine : N := 3.
Definition start_coarse : N := 4.
Definition end_coarse : N := 12.
Definition names_instrument : N := 41.
Definition key_range : N := 43.
Definition velocity_range : N := 44.
Definition turn_from_coarse : N := 45.
Definition turn_at_coarse : N := 50.
Definition names_recording : N := 53.
Definition turning : N := 54.
Definition names_class : N := 57.
Definition fixed_root : N := 58.

(** How many there are. *)
Definition all_settings : N := 61.
Definition setting_numbers : list N :=
  map N.of_nat (seq 0 (N.to_nat all_settings)).

(** What a setting is when nobody says it: cutoff, delays and lengths, the tuning
    from key to key, and the keys that a zone can fix. *)
Definition unsaid : list (N * Z) :=
  [(8, 13500%Z); (21, (-12000)%Z); (23, (-12000)%Z); (25, (-12000)%Z);
   (26, (-12000)%Z); (27, (-12000)%Z); (28, (-12000)%Z); (30, (-12000)%Z);
   (33, (-12000)%Z); (34, (-12000)%Z); (35, (-12000)%Z); (36, (-12000)%Z);
   (38, (-12000)%Z); (46, (-1)%Z); (47, (-1)%Z); (56, 100%Z); (58, (-1)%Z)].

(** The least and the most of a setting (8.1.3). *)
Definition limits : list (N * (Z * Z)) :=
  [(5, (-12000, 12000)%Z); (6, (-12000, 12000)%Z); (7, (-12000, 12000)%Z);
   (8, (1500, 13500)%Z); (9, (0, 960)%Z); (10, (-12000, 12000)%Z);
   (11, (-12000, 12000)%Z); (13, (-960, 960)%Z); (21, (-12000, 5000)%Z);
   (22, (-16000, 4500)%Z); (23, (-12000, 5000)%Z); (24, (-16000, 4500)%Z);
   (25, (-12000, 5000)%Z); (26, (-12000, 8000)%Z); (27, (-12000, 5000)%Z);
   (28, (-12000, 8000)%Z); (29, (0, 1000)%Z); (30, (-12000, 8000)%Z);
   (31, (-1200, 1200)%Z); (32, (-1200, 1200)%Z); (33, (-12000, 5000)%Z);
   (34, (-12000, 8000)%Z); (35, (-12000, 5000)%Z); (36, (-12000, 8000)%Z);
   (37, (0, 1440)%Z); (38, (-12000, 8000)%Z); (39, (-1200, 1200)%Z);
   (40, (-1200, 1200)%Z); (51, (-120, 120)%Z)].

(** Settings that mean something in an instrument only (8.5). *)
Definition instrument_only : list N :=
  [0; 1; 2; 3; 4; 12; 41; 45; 46; 47; 50; 53; 54; 57; 58].

(** What every instrument answers to (8.4), as FluidSynth takes it: velocity
    leaves the cutoff alone, and the balance is pan. In order: velocity, volume,
    expression, pan, pressure, the modulation wheel, and how much goes to the
    reverb and to the chorus. *)
Definition always_there : list mover :=
  let moves source target amount :=
    {| source := source; target := target; amount := amount; scaled_by := 0;
       transform := 0 |} in
  [moves 1282 48 960%Z; moves 1415 48 960%Z; moves 1419 48 960%Z;
   moves 650 17 500%Z; moves 13 6 50%Z; moves 129 6 50%Z;
   moves 219 16 200%Z; moves 221 15 200%Z].

(** ---- Lists ---- *)

Fixpoint entry {A} (l : list A) (i : N) : option A :=
  match l with
  | [] => None
  | x :: rest => if i =? 0 then Some x else entry rest (i - 1)
  end.

Fixpoint look {A} (i : N) (l : list (N * A)) : option A :=
  match l with
  | [] => None
  | (k, v) :: rest => if i =? k then Some v else look i rest
  end.

(** The answers of [f] for [steps] numbers from [i] on, if it has all of them. *)
Fixpoint collect {A} (f : N -> option A) (steps : nat) (i : N) (got : list A)
    : option (list A) :=
  match steps with
  | O => Some (rev_append got [])
  | S steps =>
      match f i with
      | Some a => collect f steps (i + 1) (a :: got)
      | None => None
      end
  end.

Definition each {A} (f : N -> option A) (first last : N) : option (list A) :=
  collect f (N.to_nat (last - first)) first [].

(** The last thing said about a setting. *)
Fixpoint said (g : N) (l : list (N * N)) : option N :=
  match l with
  | [] => None
  | (k, v) :: rest =>
      match said g rest with
      | Some later => Some later
      | None => if g =? k then Some v else None
      end
  end.

(** ---- Reading ---- *)

Section Reading.

  Context (byte : N -> option N) (size : N).

  Definition word (i : N) : option N :=
    match byte i, byte (i + 1) with
    | Some a, Some b => Some (a + byte_size * b)
    | _, _ => None
    end.

  Definition number (i : N) : option N :=
    match word i, word (i + 2) with
    | Some a, Some b => if b <? most_upper then Some (a + word_size * b) else None
    | _, _ => None
    end.

  Definition is_named (name : N * N) (i : N) : bool :=
    match word i, word (i + 2) with
    | Some a, Some b => (a =? fst name) && (b =? snd name)
    | _, _ => false
    end.

  (** The first chunk that is [wanted], among those that lie side by side. Each
      takes eight bytes at least, so [steps] is enough for all of them. *)
  Fixpoint find_chunk (steps : nat) (wanted : N -> bool) (i last : N) : option span :=
    match steps with
    | O => None
    | S steps =>
        match number (i + 4) with
        | None => None
        | Some length =>
            let body := i + 8 in
            let past := body + length in
            if last <? past then None
            else if wanted i then Some {| from := body; till := past |}
            else find_chunk steps wanted (past + length mod 2) last
        end
    end.

  Definition find_in (wanted : N -> bool) (s : span) : option span :=
    find_chunk (N.to_nat ((till s - from s) / 8)) wanted (from s) (till s).

  Definition chunk (t : table) (s : span) : answer span :=
    or_refuse (Lacks t) (find_in (is_named (written t)) s).

  (** A chunk of chunks. Its own name comes after that of all lists. *)
  Definition chapter (t : table) (s : span) : answer span :=
    c <- or_refuse (Lacks t)
           (find_in (fun i => is_named list_name i && is_named (written t) (i + 8)) s);;
    if from c + 4 <=? till c then Takes {| from := from c + 4; till := till c |}
    else Refuses (Breaks t).

  (** Where record [i] of a table begins, if the table has it. *)
  Definition record_at (length : N) (s : span) (i : N) : option N :=
    if from s + length * i + length <=? till s then Some (from s + length * i)
    else None.

  Definition count (length : N) (s : span) : N := (till s - from s) / length.

  (** The names at the beginning of these records are not read. *)
  Definition header_length : N := 46.
  Definition instrument_length : N := 22.
  Definition preset_length : N := 38.
  Definition name_length : N := 20.

  Definition header_at (s : span) (i : N) : option header :=
    match record_at header_length s i with
    | None => None
    | Some start =>
        let i := start + name_length in
        match number i, number (i + 4), number (i + 8), number (i + 12),
              number (i + 16), byte (i + 20), byte (i + 21), word (i + 24) with
        | Some a, Some b, Some c, Some d, Some e, Some f, Some g, Some h =>
            Some {| begins := a; ends := b; turns_from := c; turns_at := d;
                    speed := e; root := f; tuning := signed_byte g; kind := h |}
        | _, _, _, _, _, _, _, _ => None
        end
    end.

  Definition setting_at (s : span) (i : N) : option (N * N) :=
    match record_at 4 s i with
    | None => None
    | Some i =>
        match word i, word (i + 2) with
        | Some g, Some v => Some (g, v)
        | _, _ => None
        end
    end.

  Definition mover_at (s : span) (i : N) : option mover :=
    match record_at 10 s i with
    | None => None
    | Some i =>
        match word i, word (i + 2), word (i + 4), word (i + 6), word (i + 8) with
        | Some a, Some b, Some c, Some d, Some e =>
            Some {| source := a; target := b; amount := signed c; scaled_by := d;
                    transform := e |}
        | _, _, _, _, _ => None
        end
    end.

  (** A zone says where its settings and its movers begin. They end where those of
      the next one begin. *)
  Definition zone_at (bags gens mods : span) (i : N) : option zone :=
    match setting_at bags i, setting_at bags (i + 1) with
    | Some (g, m), Some (g', m') =>
        match each (setting_at gens) g g', each (mover_at mods) m m' with
        | Some s, Some l => Some {| settings := s; movers := l |}
        | _, _ => None
        end
    | _, _ => None
    end.

  (** A first zone that names nothing holds for all of them. Any other zone that
      names nothing is left out (7.3, 7.7). *)
  Definition zones_of (names : N) (l : list zone) : zones :=
    {| for_all :=
         match l with
         | [] => []
         | z :: _ =>
             match said names (settings z) with None => [z] | Some _ => [] end
         end;
       single :=
         flat_map (fun z =>
           match said names (settings z) with None => [] | Some i => [(i, z)] end) l |}.

  (** The zones from one number up to another. Each names one of [things]. *)
  Definition zones_at (bags gens mods : span) (names things first last : N)
      : option zones :=
    match each (zone_at bags gens mods) first last with
    | None => None
    | Some l =>
        let z := zones_of names l in
        if forallb (fun p => fst p <? things) (single z) then Some z else None
    end.

  Definition instrument_at (s bags gens mods : span) (recordings i : N)
      : option zones :=
    match record_at instrument_length s i, record_at instrument_length s (i + 1) with
    | Some a, Some b =>
        match word (a + name_length), word (b + name_length) with
        | Some first, Some last =>
            zones_at bags gens mods names_recording recordings first last
        | _, _ => None
        end
    | _, _ => None
    end.

  Definition preset_at (s bags gens mods : span) (instruments i : N)
      : option preset :=
    match record_at preset_length s i, record_at preset_length s (i + 1) with
    | Some a, Some b =>
        match word (a + name_length), word (a + name_length + 2),
              word (a + name_length + 4), word (b + name_length + 4) with
        | Some p, Some k, Some first, Some last =>
            match zones_at bags gens mods names_instrument instruments first last with
            | Some z => Some {| bank := k; program := p; parts := z |}
            | None => None
            end
        | _, _, _, _ => None
        end
    | _, _ => None
    end.

  (** The bit that says a recording is compressed. SoundFont 3 uses it. *)
  Definition is_compressed (h : header) : bool := (kind h / 16) mod 2 =? 1.

  (** The last record of these tables only says where the one before it ends. *)
  Definition all_of {A} (t : table) (f : N -> option A) (records : N)
      : answer (list A) :=
    or_refuse (Breaks t) (each f 0 (records - 1)).

  Definition read : answer font :=
    if negb (is_named riff 0 && is_named sfbk 8) then Refuses Not_a_font
    else if too_large <=? size then Refuses Too_large
    else
      length <- or_refuse Cut_short (number 4);;
      if size <? length + 8 then Refuses Cut_short
      else
        let file := {| from := 12; till := length + 8 |} in
        sound <- chapter Sdta file;;
        samples <- chunk Smpl sound;;
        tables <- chapter Pdta file;;
        recorded <- chunk Shdr tables;;
        headers <- all_of Shdr (header_at recorded) (count header_length recorded);;
        if existsb is_compressed headers then Refuses Compressed
        else
          named <- chunk Inst tables;;
          bags <- chunk Ibag tables;;
          gens <- chunk Igen tables;;
          mods <- chunk Imod tables;;
          instruments <-
            all_of Inst
              (instrument_at named bags gens mods (N.of_nat (List.length headers)))
              (count instrument_length named);;
          named <- chunk Phdr tables;;
          bags <- chunk Pbag tables;;
          gens <- chunk Pgen tables;;
          mods <- chunk Pmod tables;;
          presets <-
            all_of Phdr
              (preset_at named bags gens mods (N.of_nat (List.length instruments)))
              (count preset_length named);;
          Takes {| sound_at := from samples;
                   sound_size := (till samples - from samples) / 2;
                   headers := headers;
                   instruments := instruments;
                   presets := presets |}.

End Reading.

(** ---- What a key gets ---- *)

(** Whether a recording goes round, and between which samples. *)
Inductive turns :=
  | Never
  | Always (a b : N)
  | While_held (a b : N).

(** [ending] is zero, or what the recording shares with those that end each other.
    [values] has all settings in the order of their numbers. *)
Record recording := {
  first : N;
  last : N;
  around : turns;
  rate : N;
  root_key : N;
  root_tuning : Z;
  ending : N;
  values : list Z;
  moves : list mover;
  keys : N * N;
  velocities : N * N
}.

Definition within (g : N) (v : Z) : Z :=
  match look g limits with
  | Some (least, most) => Z.max least (Z.min v most)
  | None => v
  end.

Definition unsaid_is (g : N) : Z :=
  match look g unsaid with Some v => v | None => 0%Z end.

(** What the preset says is added to what the instrument says (9.4). *)
Definition value (inner outer : list (N * N)) (g : N) : Z :=
  let own := match said g inner with Some v => signed v | None => unsaid_is g end in
  let more :=
    if existsb (N.eqb g) instrument_only then 0%Z
    else match said g outer with Some v => signed v | None => 0%Z end in
  within g (own + more).

(** Two that differ in the amount only take the same place (9.5.1). *)
Definition same_place (a b : mover) : bool :=
  (source a =? source b) && (target a =? target b)
  && (scaled_by a =? scaled_by b) && (transform a =? transform b).

Fixpoint put (join : Z -> Z -> Z) (m : mover) (l : list mover) : list mover :=
  match l with
  | [] => [m]
  | o :: rest =>
      if same_place m o then
        {| source := source o; target := target o;
           amount := join (amount o) (amount m); scaled_by := scaled_by o;
           transform := transform o |} :: rest
      else o :: put join m rest
  end.

Definition replaced (_ later : Z) : Z := later.
Definition added (a b : Z) : Z := Z.max (-32768) (Z.min 32767 (a + b)).

Definition put_all (join : Z -> Z -> Z) (later l : list mover) : list mover :=
  fold_left (fun l m => put join m l) later l.

(** Of an instrument the last word counts, and a preset adds to it. *)
Definition all_movers (inner outer : list mover) : list mover :=
  filter (fun m => target m <? all_settings)
    (put_all added (put_all replaced outer [])
       (put_all replaced (put_all replaced inner []) always_there)).

(** What a zone says together with what holds for all zones beside it. The later
    of two words about a setting counts, so its own go last. *)
Definition with_all (all : list zone) (z : zone) : zone :=
  {| settings := flat_map settings all ++ settings z;
     movers := flat_map movers all ++ movers z |}.

(** How far a zone moves a place. *)
Definition offset (z : zone) (g : N) : Z :=
  match said g (settings z) with Some v => signed v | None => 0%Z end.
Definition moved (place : N) (z : zone) (fine coarse : N) : Z :=
  (Z.of_N place + offset z coarse * 32768 + offset z fine)%Z.

(** The keys or the velocities that a zone is for. *)
Definition range (g : N) (z : zone) : N * N :=
  match said g (settings z) with
  | Some v => (v mod byte_size, v / byte_size)
  | None => (0, 127)
  end.
Definition both (a b : N * N) : N * N :=
  (N.max (fst a) (fst b), N.min (snd a) (snd b)).
Definition holds (r : N * N) (k : N) : bool := (fst r <=? k) && (k <=? snd r).
Definition is_some (r : N * N) : bool := fst r <=? snd r.

(** Nothing shorter goes round. *)
Definition shortest_turn : Z := 2.

(** A place in a header that is before the recording or behind all samples stands
    for the recording's [own] begin or end. *)
Definition named_place (samples : N) (h : header) (place own : N) : N :=
  if (place <? begins h) || (samples <? place) then own else place.

(** No zone moves the part that goes round out of the recording. *)
Definition kept_inside (samples : N) (h : header) (place : Z) : Z :=
  Z.max (Z.of_N (begins h)) (Z.min place (Z.of_N (N.min (ends h) samples))).

(** The part that goes round. Fonts also name it wrongly, and this finds the part
    that FluidSynth plays then. The lower of the two places always comes first. *)
Definition turns_of (samples : N) (h : header) (inner : zone) : turns :=
  let c := kept_inside samples h
    (moved (named_place samples h (N.min (turns_from h) (turns_at h)) (begins h))
      inner turn_from_fine turn_from_coarse) in
  let d := kept_inside samples h
    (moved (named_place samples h (N.max (turns_from h) (turns_at h)) (ends h))
      inner turn_at_fine turn_at_coarse) in
  let low := Z.min c d in
  let high := Z.max c d in
  let way :=
    match said turning (settings inner) with Some v => v mod 4 | None => 0 end in
  if (low + shortest_turn <=? high)%Z then
    if way =? 1 then Always (Z.to_N low) (Z.to_N high)
    else if way =? 3 then While_held (Z.to_N low) (Z.to_N high)
    else Never
  else Never.

(** A recording that would begin behind the part that goes round begins with it. *)
Definition first_of (place : N) (part : turns) : N :=
  match part with
  | Never => place
  | Always c d | While_held c d => if d <=? place then c else place
  end.

(** One zone of an instrument in one zone of a preset gives one recording, or none
    if nothing is left of it. *)
Definition recording_of (samples : N) (h : header) (inner outer : zone)
    : list recording :=
  let a := moved (begins h) inner start_fine start_coarse in
  let b := Z.min (moved (ends h) inner end_fine end_coarse) (Z.of_N samples) in
  let part := turns_of samples h inner in
  let ks := both (range key_range inner) (range key_range outer) in
  let vs := both (range velocity_range inner) (range velocity_range outer) in
  let fixed := value (settings inner) [] fixed_root in
  if (0 <=? a)%Z && (a <? b)%Z && (0 <? speed h) && is_some ks && is_some vs then
    [{| first := first_of (Z.to_N a) part;
        last := Z.to_N b;
        around := part;
        rate := speed h;
        root_key := if (fixed <? 0)%Z then root h else Z.to_N fixed;
        root_tuning := tuning h;
        ending :=
          match said names_class (settings inner) with Some v => v | None => 0 end;
        values := map (value (settings inner) (settings outer)) setting_numbers;
        moves := all_movers (movers inner) (movers outer);
        keys := ks;
        velocities := vs |}]
  else [].

(** Everything that a preset can play. It is found once, when a channel takes the
    preset, and [struck] picks from it for each key. *)
Definition recordings (f : font) (p : preset) : list recording :=
  flat_map (fun o =>
    match entry (instruments f) (fst o) with
    | None => []
    | Some i =>
        flat_map (fun n =>
          match entry (headers f) (fst n) with
          | None => []
          | Some h =>
              recording_of (sound_size f) h (with_all (for_all i) (snd n))
                (with_all (for_all (parts p)) (snd o))
          end) (single i)
    end) (single (parts p)).

Definition gets (key velocity : N) (r : recording) : bool :=
  holds (keys r) key && holds (velocities r) velocity.

(** Each recording has a number, by which a note names it. *)
Fixpoint numbered (n : N) (l : list recording) : list (N * recording) :=
  match l with
  | [] => []
  | r :: rest => (n, r) :: numbered (n + 1) rest
  end.

Definition struck (l : list (N * recording)) (key velocity : N)
    : list (N * recording) :=
  filter (fun r => gets key velocity (snd r)) l.

(** The bank of the drum kits. *)
Definition drums : N := 128.

Definition is_called (b p : N) (x : preset) : bool :=
  (bank x =? b) && (program x =? p).

(** The preset that a channel plays. Where the font has none of this bank, drums
    play the standard kit and everything else the same program of bank 0. *)
Definition preset_for (f : font) (b p : N) : option preset :=
  match find (is_called b p) (presets f) with
  | Some x => Some x
  | None => find (if b =? drums then is_called drums 0 else is_called 0 p) (presets f)
  end.

(** ---- What the words above mean ---- *)

(** A zone of a preset that is for the key, and in its instrument each zone that
    is for the key: this is how the format describes it. *)
Definition hears (z : zone) (key velocity : N) : bool :=
  holds (range key_range z) key && holds (range velocity_range z) velocity.

Definition zone_by_zone (f : font) (p : preset) (key velocity : N) : list recording :=
  flat_map (fun o =>
    match entry (instruments f) (fst o) with
    | None => []
    | Some i =>
        let outer := with_all (for_all (parts p)) (snd o) in
        if hears outer key velocity then
          flat_map (fun n =>
            match entry (headers f) (fst n) with
            | None => []
            | Some h =>
                let inner := with_all (for_all i) (snd n) in
                if hears inner key velocity
                then recording_of (sound_size f) h inner outer
                else []
            end) (single i)
        else []
    end) (single (parts p)).

(** The recording and the part that goes round are among [samples]. That part can
    begin before the recording, but the recording never begins behind it. *)
Definition lies_inside (samples : N) (r : recording) : Prop :=
  first r < last r <= samples /\ 0 < rate r /\
  match around r with
  | Never => True
  | Always a b | While_held a b => first r < b /\ a < b <= samples
  end.

Definition has_zone (z : zones) (x : zone) : Prop :=
  In x (for_all z) \/ exists i, In (i, x) (single z).
Definition is_zone_of (f : font) (x : zone) : Prop :=
  (exists z, In z (instruments f) /\ has_zone z x) \/
  (exists p, In p (presets f) /\ has_zone (parts p) x).

(** What two bytes can say. *)
Definition small_zone (z : zone) : Prop :=
  (forall g v, In (g, v) (settings z) -> v < word_size) /\
  (forall m, In m (movers z) -> (-32768 <= amount m < 32768)%Z).

(** A file of which only the first [n] bytes are there. *)
Definition cut (n : N) (byte : N -> option N) (i : N) : option N :=
  if i <? n then byte i else None.

(** The bytes of a file of this size. *)
Definition is_file (byte : N -> option N) (size : N) : Prop :=
  forall i b, byte i = Some b -> i < size /\ b < byte_size.

(** ---- Lists ---- *)

Lemma collect_in : forall A (f : N -> option A) steps i got l,
  collect f steps i got = Some l ->
  forall x, In x l -> In x got \/ exists j, f j = Some x.
Proof.
  intros A f steps. induction steps as [| steps IH]; intros i got l H x Hx.
  - cbn [collect] in H. injection H as <-. left.
    rewrite rev_append_rev, app_nil_r in Hx. apply in_rev. exact Hx.
  - cbn [collect] in H. destruct (f i) as [a |] eqn:E; [| discriminate].
    destruct (IH _ _ _ H x Hx) as [[<- | Hgot] | Hj].
    + right. exists i. exact E.
    + left. exact Hgot.
    + right. exact Hj.
Qed.

Lemma each_in : forall A (f : N -> option A) a b l,
  each f a b = Some l -> forall x, In x l -> exists j, f j = Some x.
Proof.
  intros A f a b l H x Hx. unfold each in H.
  destruct (collect_in _ _ _ _ _ _ H x Hx) as [[] | Hj]. exact Hj.
Qed.

Lemma entry_there : forall A (l : list A) i,
  i < N.of_nat (List.length l) -> exists x, entry l i = Some x.
Proof.
  intros A l. induction l as [| x l IH]; intros i H.
  - cbn [List.length] in H. lia.
  - cbn [entry]. destruct (N.eqb_spec i 0); [exists x; reflexivity |].
    apply IH. cbn [List.length] in H. lia.
Qed.

Lemma entry_in : forall A (l : list A) i x, entry l i = Some x -> In x l.
Proof.
  intros A l. induction l as [| y l IH]; intros i x H; [discriminate |].
  cbn [entry] in H. destruct (i =? 0).
  - injection H as <-. left. reflexivity.
  - right. exact (IH _ _ H).
Qed.

Lemma said_in : forall g l v, said g l = Some v -> In (g, v) l.
Proof.
  intros g l v. induction l as [| [k u] l IH]; [discriminate |].
  cbn [said]. destruct (said g l) as [later |].
  - intros H. right. exact (IH H).
  - destruct (N.eqb_spec g k) as [-> |]; [| discriminate].
    intros H. injection H as <-. left. reflexivity.
Qed.

Lemma filter_over : forall A B (g : B -> bool) (f : A -> list B) l,
  filter g (flat_map f l) = flat_map (fun x => filter g (f x)) l.
Proof.
  intros A B g f l. induction l as [| x l IH]; [reflexivity |].
  cbn [flat_map]. rewrite filter_app, IH. reflexivity.
Qed.

Lemma flat_map_nothing : forall A B (f : A -> list B) l,
  (forall x, f x = []) -> flat_map f l = [].
Proof.
  intros A B f l H. induction l as [| x l IH]; [reflexivity |].
  cbn [flat_map]. rewrite H, IH. reflexivity.
Qed.

(** ---- Reading stays inside ---- *)

Lemma and_then_takes : forall A B (a : answer A) (f : A -> answer B) b,
  and_then a f = Takes b -> exists x, a = Takes x /\ f x = Takes b.
Proof.
  intros A B a f b H. destruct a as [x |]; [| discriminate].
  exists x. split; [reflexivity | exact H].
Qed.

Lemma or_refuse_takes : forall A r (a : option A) x,
  or_refuse r a = Takes x -> a = Some x.
Proof. intros A r a x H. destruct a; cbn in H; congruence. Qed.

Lemma find_chunk_inside : forall byte wanted last steps i c,
  find_chunk byte steps wanted i last = Some c ->
  i <= from c /\ from c <= till c /\ till c <= last.
Proof.
  intros byte wanted last steps. induction steps as [| steps IH]; intros i c H;
    [discriminate |].
  cbn [find_chunk] in H. destruct (number byte (i + 4)) as [size |]; [| discriminate].
  cbv zeta in H. destruct (last <? i + 8 + size) eqn:Hin; [discriminate |].
  apply N.ltb_ge in Hin.
  destruct (wanted i).
  - injection H as <-. cbn [from till]. lia.
  - apply IH in H. destruct H as (H1 & H2 & H3). split; [| split; assumption].
    apply N.le_trans with (i + 8 + size + size mod 2); [| exact H1].
    apply N.le_trans with (i + 8 + size); [lia | apply N.le_add_r].
Qed.

Lemma find_in_inside : forall byte wanted s c,
  find_in byte wanted s = Some c -> from c <= till c /\ till c <= till s.
Proof.
  intros byte wanted s c H. unfold find_in in H. apply find_chunk_inside in H.
  tauto.
Qed.

Lemma chunk_inside : forall byte t s c,
  chunk byte t s = Takes c -> from c <= till c /\ till c <= till s.
Proof.
  intros byte t s c H. unfold chunk in H. apply or_refuse_takes in H.
  exact (find_in_inside _ _ _ _ H).
Qed.

Lemma chapter_inside : forall byte t s c,
  chapter byte t s = Takes c -> from c <= till c /\ till c <= till s.
Proof.
  intros byte t s c H. unfold chapter in H.
  apply and_then_takes in H. destruct H as (c0 & H0 & H). cbv beta in H.
  apply or_refuse_takes in H0. apply find_in_inside in H0.
  destruct (from c0 + 4 <=? till c0) eqn:Hname; [| discriminate].
  apply N.leb_le in Hname.
  injection H as <-. cbn [from till]. split; [exact Hname | exact (proj2 H0)].
Qed.

Lemma all_of_in : forall A t (f : N -> option A) n l,
  all_of t f n = Takes l -> forall x, In x l -> exists i, f i = Some x.
Proof.
  intros A t f n l H. unfold all_of in H. apply or_refuse_takes in H.
  exact (each_in _ _ _ _ _ H).
Qed.

(** Where everything of a font comes from. *)
Lemma read_says : forall byte size f,
  read byte size = Takes f ->
  sound_at f + 2 * sound_size f <= size /\ size < too_large /\
  existsb is_compressed (headers f) = false /\
  (forall h, In h (headers f) -> exists s i, header_at byte s i = Some h) /\
  (forall z, In z (instruments f) -> exists s bags gens mods i,
     instrument_at byte s bags gens mods (N.of_nat (List.length (headers f))) i
       = Some z) /\
  (forall p, In p (presets f) -> exists s bags gens mods i,
     preset_at byte s bags gens mods (N.of_nat (List.length (instruments f))) i
       = Some p).
Proof.
  intros byte size f H. unfold read in H.
  destruct (negb _); [discriminate |].
  destruct (too_large <=? size) eqn:Hsize; [discriminate |].
  apply N.leb_gt in Hsize.
  apply and_then_takes in H. destruct H as (declared & _ & H). cbv beta in H.
  destruct (size <? declared + 8) eqn:Hwhole; [discriminate |].
  apply N.ltb_ge in Hwhole.
  cbv zeta in H.
  apply and_then_takes in H. destruct H as (sound & Hsound & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (samples & Hsamples & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (tables & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (recorded & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (hs & Hhs & H). cbv beta in H.
  destruct (existsb is_compressed hs) eqn:Ekinds; [discriminate |].
  apply and_then_takes in H. destruct H as (n1 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (b1 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (g1 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (m1 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (zs & Hzs & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (n2 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (b2 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (g2 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (m2 & _ & H). cbv beta in H.
  apply and_then_takes in H. destruct H as (ps & Hps & H). cbv beta in H.
  injection H as <-. cbn [sound_at sound_size headers instruments presets].
  apply chapter_inside in Hsound. apply chunk_inside in Hsamples.
  cbn [from till] in Hsound.
  split; [| split; [exact Hsize | split; [exact Ekinds | split; [| split]]]].
  - pose proof (N.Div0.mul_div_le (till samples - from samples) 2) as Hhalf. lia.
  - intros h Hh. destruct (all_of_in _ _ _ _ _ Hhs h Hh) as (i & Hi).
    exists recorded, i. exact Hi.
  - intros z Hz. destruct (all_of_in _ _ _ _ _ Hzs z Hz) as (i & Hi).
    exists n1, b1, g1, m1, i. exact Hi.
  - intros p Hp. destruct (all_of_in _ _ _ _ _ Hps p Hp) as (i & Hi).
    exists n2, b2, g2, m2, i. exact Hi.
Qed.

(** ---- What is promised ---- *)

Lemma kept_inside_is : forall samples h p,
  (Z.of_N (begins h) <= kept_inside samples h p)%Z /\
  (kept_inside samples h p = Z.of_N (begins h) \/
   (kept_inside samples h p <= Z.of_N (N.min (ends h) samples))%Z).
Proof. intros samples h p. unfold kept_inside. lia. Qed.

(** Whatever a font says, the part that goes round lies where the header has its
    recording. *)
Theorem what_goes_round_lies_in_its_recording : forall samples h inner a b,
  turns_of samples h inner = Always a b \/ turns_of samples h inner = While_held a b ->
  begins h <= a /\ a + 2 <= b /\ b <= ends h /\ b <= samples.
Proof.
  intros samples h inner a b. unfold turns_of, shortest_turn. cbv zeta.
  pose proof (kept_inside_is samples h
    (moved (named_place samples h (N.min (turns_from h) (turns_at h)) (begins h))
      inner turn_from_fine turn_from_coarse)) as Hc.
  pose proof (kept_inside_is samples h
    (moved (named_place samples h (N.max (turns_from h) (turns_at h)) (ends h))
      inner turn_at_fine turn_at_coarse)) as Hd.
  revert Hc Hd.
  generalize (kept_inside samples h
    (moved (named_place samples h (N.min (turns_from h) (turns_at h)) (begins h))
      inner turn_from_fine turn_from_coarse)) as c.
  generalize (kept_inside samples h
    (moved (named_place samples h (N.max (turns_from h) (turns_at h)) (ends h))
      inner turn_at_fine turn_at_coarse)) as d.
  intros d c Hc Hd.
  destruct (Z.leb_spec (Z.min c d + 2) (Z.max c d)) as [Hlong | _];
    [| intros [H | H]; discriminate].
  destruct (_ =? 1); [| destruct (_ =? 3)].
  - intros [H | H]; [| discriminate]. injection H as <- <-. lia.
  - intros [H | H]; [discriminate |]. injection H as <- <-. lia.
  - intros [H | H]; discriminate.
Qed.

(** A part that the header names rightly, and that no zone moves, stays as it is,
    whichever way the zone has it go round. *)
Theorem a_part_named_rightly_stays : forall samples h inner way,
  begins h <= turns_from h -> turns_from h + 2 <= turns_at h ->
  turns_at h <= ends h -> ends h <= samples ->
  offset inner turn_from_fine = 0%Z -> offset inner turn_from_coarse = 0%Z ->
  offset inner turn_at_fine = 0%Z -> offset inner turn_at_coarse = 0%Z ->
  said turning (settings inner) = Some way ->
  turns_of samples h inner =
    if way mod 4 =? 1 then Always (turns_from h) (turns_at h)
    else if way mod 4 =? 3 then While_held (turns_from h) (turns_at h)
    else Never.
Proof.
  intros samples h inner way H1 H2 H3 H4 E1 E2 E3 E4 Eway.
  assert (Hnamed : forall p own, begins h <= p -> p <= ends h ->
    named_place samples h p own = p).
  { intros p own Hp Hq. unfold named_place.
    destruct (N.ltb_spec p (begins h)); [lia |].
    destruct (N.ltb_spec samples p); [lia | reflexivity]. }
  assert (Hkept : forall p, begins h <= p -> p <= ends h ->
    kept_inside samples h (Z.of_N p) = Z.of_N p).
  { intros p Hp Hq. unfold kept_inside. lia. }
  assert (Hmoved : forall p fine coarse, offset inner fine = 0%Z ->
    offset inner coarse = 0%Z -> moved p inner fine coarse = Z.of_N p).
  { intros p fine coarse Hf Hc. unfold moved. rewrite Hf, Hc. lia. }
  unfold turns_of, shortest_turn. cbv zeta. rewrite Eway.
  replace (N.min (turns_from h) (turns_at h)) with (turns_from h) by lia.
  replace (N.max (turns_from h) (turns_at h)) with (turns_at h) by lia.
  rewrite (Hnamed (turns_from h)) by lia. rewrite (Hnamed (turns_at h)) by lia.
  rewrite (Hmoved _ _ _ E1 E2), (Hmoved _ _ _ E3 E4).
  rewrite (Hkept (turns_from h)) by lia. rewrite (Hkept (turns_at h)) by lia.
  replace (Z.min (Z.of_N (turns_from h)) (Z.of_N (turns_at h)))
    with (Z.of_N (turns_from h)) by lia.
  replace (Z.max (Z.of_N (turns_from h)) (Z.of_N (turns_at h)))
    with (Z.of_N (turns_at h)) by lia.
  rewrite !N2Z.id.
  destruct (Z.leb_spec (Z.of_N (turns_from h) + 2) (Z.of_N (turns_at h)));
    [reflexivity | lia].
Qed.

Lemma recording_inside : forall samples h inner outer r,
  In r (recording_of samples h inner outer) -> lies_inside samples r.
Proof.
  intros samples h inner outer r. unfold recording_of. cbv zeta.
  set (a := moved (begins h) inner start_fine start_coarse).
  set (b := moved (ends h) inner end_fine end_coarse).
  destruct (_ && _) eqn:E; [| intros []]. intros [<- | []].
  apply andb_prop in E. destruct E as [E _].
  apply andb_prop in E. destruct E as [E _].
  apply andb_prop in E. destruct E as [E Hspeed].
  apply andb_prop in E. destruct E as [Ha Hab].
  apply Z.leb_le in Ha. apply Z.ltb_lt in Hab. apply N.ltb_lt in Hspeed.
  unfold lies_inside. cbn [first last rate around].
  destruct (turns_of samples h inner) as [| c d | c d] eqn:Et; cbn [first_of].
  - split; [lia | split; [exact Hspeed | exact I]].
  - pose proof (what_goes_round_lies_in_its_recording _ _ _ _ _ (or_introl Et)).
    destruct (N.leb_spec d (Z.to_N a)); lia.
  - pose proof (what_goes_round_lies_in_its_recording _ _ _ _ _ (or_intror Et)).
    destruct (N.leb_spec d (Z.to_N a)); lia.
Qed.

(** The numbers go up by one, so the number of a recording finds it. *)
Theorem a_number_finds_its_recording : forall l n i r,
  In (i, r) (numbered n l) ->
  n <= i < n + N.of_nat (List.length l) /\ entry l (i - n) = Some r.
Proof.
  intros l. induction l as [| x l IH]; intros n i r H; [contradiction |].
  cbn [numbered In] in H. cbn [List.length entry]. destruct H as [H | H].
  - injection H as <- <-. rewrite N.sub_diag. split; [lia | reflexivity].
  - apply IH in H. destruct H as [H1 H2]. split; [lia |].
    destruct (N.eqb_spec (i - n) 0); [lia |].
    replace (i - n - 1) with (i - (n + 1)) by lia. exact H2.
Qed.

(** Whatever file is read and whatever key is struck, the recordings that come
    out lie inside the file, and so does the part of them that goes round. *)
Theorem a_key_gets_recordings_inside_the_file : forall byte size f,
  read byte size = Takes f ->
  sound_at f + 2 * sound_size f <= size /\
  forall p n key velocity i r,
    In (i, r) (struck (numbered n (recordings f p)) key velocity) ->
    lies_inside (sound_size f) r.
Proof.
  intros byte size f H. split; [exact (proj1 (read_says _ _ _ H)) |].
  intros p n key velocity i r Hr. apply filter_In in Hr. destruct Hr as [Hr _].
  apply a_number_finds_its_recording in Hr. destruct Hr as [_ Hr].
  apply entry_in in Hr. apply in_flat_map in Hr. destruct Hr as (o & _ & Hr).
  destruct (entry (instruments f) (fst o)) as [z |]; [| contradiction].
  apply in_flat_map in Hr. destruct Hr as (m & _ & Hr).
  destruct (entry (headers f) (fst m)) as [h |]; [| contradiction].
  exact (recording_inside _ _ _ _ _ Hr).
Qed.

Lemma cut_word : forall n byte i v,
  word (cut n byte) i = Some v -> word byte i = Some v.
Proof.
  intros n byte i v. unfold word, cut. destruct (i <? n); [| discriminate].
  destruct (i + 1 <? n); [exact (fun H => H) |].
  destruct (byte i); discriminate.
Qed.

Lemma cut_number : forall n byte i v,
  number (cut n byte) i = Some v -> number byte i = Some v.
Proof.
  intros n byte i v. unfold number.
  destruct (word (cut n byte) i) as [a |] eqn:E1; [| discriminate].
  destruct (word (cut n byte) (i + 2)) as [b |] eqn:E2; [| discriminate].
  rewrite (cut_word _ _ _ _ E1), (cut_word _ _ _ _ E2). exact (fun H => H).
Qed.

(** A file that ends before the end that it names is refused. *)
Theorem a_file_cut_short_is_refused : forall byte declared n,
  number byte 4 = Some declared -> n < declared + 8 ->
  exists why, read (cut n byte) n = Refuses why.
Proof.
  intros byte declared n Hdeclared Hn. unfold read.
  destruct (negb _); [eexists; reflexivity |].
  destruct (too_large <=? n); [eexists; reflexivity |].
  destruct (number (cut n byte) 4) as [d |] eqn:E; [| eexists; reflexivity].
  apply cut_number in E. assert (d = declared) as -> by congruence.
  cbn [or_refuse and_then].
  destruct (N.ltb_spec n (declared + 8)); [eexists; reflexivity | lia].
Qed.

Theorem compressed_recordings_are_refused : forall byte size f h,
  read byte size = Takes f -> In h (headers f) -> is_compressed h = false.
Proof.
  intros byte size f h H Hh. apply read_says in H.
  destruct H as (_ & _ & Hkinds & _).
  destruct (is_compressed h) eqn:E; [| reflexivity]. exfalso.
  assert (Hyes : existsb is_compressed (headers f) = true)
    by (apply existsb_exists; exists h; split; [exact Hh | exact E]).
  congruence.
Qed.

Lemma zones_of_in : forall names l x, has_zone (zones_of names l) x -> In x l.
Proof.
  intros names l x. unfold has_zone, zones_of. cbn [for_all single].
  intros [H | (i & H)].
  - destruct l as [| z l]; [contradiction |].
    destruct (said names (settings z)); [contradiction |].
    destruct H as [<- | []]. left. reflexivity.
  - apply in_flat_map in H. destruct H as (z & Hz & H).
    destruct (said names (settings z)); [| contradiction].
    destruct H as [H | []]. injection H as _ <-. exact Hz.
Qed.

Lemma zones_at_says : forall byte bags gens mods names things a b z,
  zones_at byte bags gens mods names things a b = Some z ->
  (forall i x, In (i, x) (single z) -> i < things) /\
  (forall x, has_zone z x -> exists j, zone_at byte bags gens mods j = Some x).
Proof.
  intros byte bags gens mods names things a b z H. unfold zones_at in H.
  destruct (each (zone_at byte bags gens mods) a b) as [l |] eqn:E; [| discriminate].
  cbv zeta in H. destruct (forallb _ _) eqn:Ef; [| discriminate]. injection H as <-.
  split.
  - intros i x Hin. rewrite forallb_forall in Ef. specialize (Ef _ Hin).
    apply N.ltb_lt in Ef. exact Ef.
  - intros x Hx. apply zones_of_in in Hx. exact (each_in _ _ _ _ _ E x Hx).
Qed.

Lemma instrument_at_says : forall byte s bags gens mods things i z,
  instrument_at byte s bags gens mods things i = Some z ->
  (forall i x, In (i, x) (single z) -> i < things) /\
  (forall x, has_zone z x -> exists j, zone_at byte bags gens mods j = Some x).
Proof.
  intros byte s bags gens mods things i z H. unfold instrument_at in H.
  destruct (record_at instrument_length s i); [| discriminate].
  destruct (record_at instrument_length s (i + 1)); [| discriminate].
  destruct (word byte _); [| discriminate]. destruct (word byte _); [| discriminate].
  exact (zones_at_says _ _ _ _ _ _ _ _ _ H).
Qed.

Lemma preset_at_says : forall byte s bags gens mods things i p,
  preset_at byte s bags gens mods things i = Some p ->
  (forall i x, In (i, x) (single (parts p)) -> i < things) /\
  (forall x, has_zone (parts p) x -> exists j, zone_at byte bags gens mods j = Some x).
Proof.
  intros byte s bags gens mods things i p H. unfold preset_at in H.
  destruct (record_at preset_length s i); [| discriminate].
  destruct (record_at preset_length s (i + 1)); [| discriminate].
  destruct (word byte _); [| discriminate]. destruct (word byte _); [| discriminate].
  destruct (word byte _); [| discriminate]. destruct (word byte _); [| discriminate].
  destruct (zones_at _ _ _ _ _ _ _ _) as [z |] eqn:E; [| discriminate].
  injection H as <-. cbn [parts]. exact (zones_at_says _ _ _ _ _ _ _ _ _ E).
Qed.

(** No zone names a recording or an instrument that the font does not have, so
    [recordings] never leaves one out for that. *)
Theorem a_font_has_what_it_names : forall byte size f,
  read byte size = Takes f ->
  (forall z i x, In z (instruments f) -> In (i, x) (single z) ->
     exists h, entry (headers f) i = Some h) /\
  (forall p i x, In p (presets f) -> In (i, x) (single (parts p)) ->
     exists z, entry (instruments f) i = Some z).
Proof.
  intros byte size f H. apply read_says in H.
  destruct H as (_ & _ & _ & _ & Hi & Hp). split.
  - intros z i x Hz Hx. destruct (Hi z Hz) as (s & bags & gens & mods & j & E).
    apply instrument_at_says in E. apply entry_there. exact (proj1 E i x Hx).
  - intros p i x Hin Hx. destruct (Hp p Hin) as (s & bags & gens & mods & j & E).
    apply preset_at_says in E. apply entry_there. exact (proj1 E i x Hx).
Qed.

Lemma holds_both : forall a b k, holds (both a b) k = holds a k && holds b k.
Proof.
  intros [a1 a2] [b1 b2] k. unfold holds, both. cbn [fst snd].
  destruct (N.leb_spec (N.max a1 b1) k), (N.leb_spec k (N.min a2 b2)),
    (N.leb_spec a1 k), (N.leb_spec k a2), (N.leb_spec b1 k), (N.leb_spec k b2);
    try reflexivity; lia.
Qed.

Lemma recording_gets : forall samples h inner outer key velocity,
  filter (gets key velocity) (recording_of samples h inner outer) =
  if hears outer key velocity && hears inner key velocity
  then recording_of samples h inner outer else [].
Proof.
  intros samples h inner outer key velocity. unfold recording_of. cbv zeta.
  destruct (_ && is_some _); [| destruct (_ && _); reflexivity].
  cbn [filter]. unfold gets, hears. cbn [keys velocities]. rewrite !holds_both.
  destruct (holds (range key_range inner) key), (holds (range key_range outer) key),
    (holds (range velocity_range inner) velocity),
    (holds (range velocity_range outer) velocity); reflexivity.
Qed.

Lemma struck_is : forall l n key velocity,
  map snd (struck (numbered n l) key velocity) = filter (gets key velocity) l.
Proof.
  intros l. induction l as [| r l IH]; intros n key velocity; [reflexivity |].
  specialize (IH (n + 1) key velocity). unfold struck in *.
  cbn [numbered filter snd]. destruct (gets key velocity r); cbn [map snd];
    rewrite IH; reflexivity.
Qed.

(** Finding all recordings of a preset first and picking from them gives what the
    format says, in the same order. *)
Theorem picking_is_zone_by_zone : forall f p n key velocity,
  map snd (struck (numbered n (recordings f p)) key velocity) =
  zone_by_zone f p key velocity.
Proof.
  intros f p n key velocity. rewrite struck_is. unfold recordings, zone_by_zone.
  rewrite filter_over. apply flat_map_ext. intros [i o]. cbn [fst snd].
  destruct (entry (instruments f) i) as [z |]; [| reflexivity].
  cbv zeta. rewrite filter_over.
  destruct (hears (with_all (for_all (parts p)) o) key velocity) eqn:Eo.
  - apply flat_map_ext. intros [j m]. cbn [fst snd].
    destruct (entry (headers f) j) as [h |]; [| reflexivity].
    rewrite recording_gets, Eo. reflexivity.
  - apply flat_map_nothing. intros [j m]. cbn [fst snd].
    destruct (entry (headers f) j) as [h |]; [| reflexivity].
    rewrite recording_gets, Eo. reflexivity.
Qed.

Lemma look_in : forall A i (l : list (N * A)) v, look i l = Some v -> In (i, v) l.
Proof.
  intros A i l v. induction l as [| [k u] l IH]; [discriminate |].
  cbn [look]. destruct (N.eqb_spec i k) as [-> |].
  - intros H. injection H as <-. left. reflexivity.
  - intros H. right. exact (IH H).
Qed.

Lemma limits_are_ranges :
  forallb (fun l => fst (snd l) <=? snd (snd l))%Z limits = true.
Proof. vm_compute. reflexivity. Qed.

(** Whatever a preset adds, a setting keeps to its limits. *)
Theorem a_setting_keeps_to_its_limits : forall inner outer g least most,
  look g limits = Some (least, most) ->
  (least <= value inner outer g <= most)%Z.
Proof.
  intros inner outer g least most H. unfold value, within. cbv zeta. rewrite H.
  cbv beta iota.
  pose proof limits_are_ranges as R. rewrite forallb_forall in R.
  specialize (R _ (look_in _ _ _ _ H)). cbn [fst snd] in R. apply Z.leb_le in R.
  lia.
Qed.

(** ---- The numbers fit ---- *)

Lemma word_small : forall byte size i v,
  is_file byte size -> word byte i = Some v -> i + 1 < size /\ v < word_size.
Proof.
  intros byte size i v Hfile H. unfold is_file in Hfile. unfold word in H.
  destruct (byte i) as [a |] eqn:Ea; [| discriminate].
  destruct (byte (i + 1)) as [b |] eqn:Eb; [| discriminate].
  assert (v = a + byte_size * b) as -> by congruence.
  apply Hfile in Ea, Eb. unfold byte_size, word_size in *. lia.
Qed.

Lemma number_small : forall byte size i v,
  is_file byte size -> number byte i = Some v -> i + 3 < size /\ v < too_large.
Proof.
  intros byte size i v Hfile H. unfold number in H.
  destruct (word byte i) as [a |] eqn:Ea; [| discriminate].
  destruct (word byte (i + 2)) as [b |] eqn:Eb; [| discriminate].
  destruct (b <? most_upper) eqn:Hb; [| discriminate].
  assert (v = a + word_size * b) as -> by congruence.
  apply N.ltb_lt in Hb.
  apply (word_small _ _ _ _ Hfile) in Ea, Eb.
  unfold word_size, too_large, most_upper in *. lia.
Qed.

Lemma signed_small : forall v,
  v < word_size -> (-32768 <= signed v < 32768)%Z.
Proof.
  intros v H. unfold signed, half_word, word_size in *.
  destruct (N.ltb_spec v 32768); lia.
Qed.

Lemma zone_at_small : forall byte size bags gens mods i z,
  is_file byte size -> zone_at byte bags gens mods i = Some z -> small_zone z.
Proof.
  intros byte size bags gens mods i z Hfile H. unfold zone_at in H.
  destruct (setting_at byte bags i) as [[g m] |]; [| discriminate].
  destruct (setting_at byte bags (i + 1)) as [[g' m'] |]; [| discriminate].
  destruct (each (setting_at byte gens) g g') as [s |] eqn:Es; [| discriminate].
  destruct (each (mover_at byte mods) m m') as [l |] eqn:El; [| discriminate].
  injection H as <-. split; cbn [settings movers].
  - intros k v Hin. destruct (each_in _ _ _ _ _ Es _ Hin) as (j & Hj).
    unfold setting_at in Hj. destruct (record_at 4 gens j) as [at_ |]; [| discriminate].
    destruct (word byte at_); [| discriminate].
    destruct (word byte (at_ + 2)) as [u |] eqn:Eu; [| discriminate].
    injection Hj as _ <-. exact (proj2 (word_small _ _ _ _ Hfile Eu)).
  - intros x Hin. destruct (each_in _ _ _ _ _ El _ Hin) as (j & Hj).
    unfold mover_at in Hj. destruct (record_at 10 mods j) as [at_ |]; [| discriminate].
    destruct (word byte at_); [| discriminate].
    destruct (word byte (at_ + 2)); [| discriminate].
    destruct (word byte (at_ + 4)) as [u |] eqn:Eu; [| discriminate].
    destruct (word byte (at_ + 6)); [| discriminate].
    destruct (word byte (at_ + 8)); [| discriminate].
    injection Hj as <-. cbn [amount]. apply signed_small.
    exact (proj2 (word_small _ _ _ _ Hfile Eu)).
Qed.

(** A whole number has 31 bits in a browser. Places in the file, everything that
    a recording says and the end of every chunk fit into them. *)
Theorem the_numbers_fit : forall byte size f,
  is_file byte size -> read byte size = Takes f ->
  size < too_large /\
  (forall i length, number byte (i + 4) = Some length ->
     i + 8 + length < 2147483648) /\
  (forall h, In h (headers f) ->
     begins h < too_large /\ ends h < too_large /\ turns_from h < too_large /\
     turns_at h < too_large /\ speed h < too_large) /\
  (forall z, is_zone_of f z -> small_zone z).
Proof.
  intros byte size f Hfile H. apply read_says in H.
  destruct H as (_ & Hsize & _ & Hh & Hi & Hp).
  split; [exact Hsize | split; [| split]].
  - intros i length H. apply (number_small _ _ _ _ Hfile) in H.
    unfold too_large in *. lia.
  - intros h Hin. destruct (Hh h Hin) as (s & i & E). unfold header_at in E.
    destruct (record_at header_length s i) as [start |]; [| discriminate].
    cbv zeta in E.
    destruct (number byte (start + name_length)) as [n1 |] eqn:E1; [| discriminate].
    destruct (number byte (start + name_length + 4)) as [n2 |] eqn:E2;
      [| discriminate].
    destruct (number byte (start + name_length + 8)) as [n3 |] eqn:E3;
      [| discriminate].
    destruct (number byte (start + name_length + 12)) as [n4 |] eqn:E4;
      [| discriminate].
    destruct (number byte (start + name_length + 16)) as [n5 |] eqn:E5;
      [| discriminate].
    destruct (byte (start + name_length + 20)); [| discriminate].
    destruct (byte (start + name_length + 21)); [| discriminate].
    destruct (word byte (start + name_length + 24)); [| discriminate].
    injection E as <-. cbn [begins ends turns_from turns_at speed].
    apply (number_small _ _ _ _ Hfile) in E1, E2, E3, E4, E5. tauto.
  - intros z [(zs & Hin & Hz) | (p & Hin & Hz)].
    + destruct (Hi zs Hin) as (s & bags & gens & mods & j & E).
      apply instrument_at_says in E. destruct (proj2 E z Hz) as (k & Ek).
      exact (zone_at_small _ _ _ _ _ _ _ Hfile Ek).
    + destruct (Hp p Hin) as (s & bags & gens & mods & j & E).
      apply preset_at_says in E. destruct (proj2 E z Hz) as (k & Ek).
      exact (zone_at_small _ _ _ _ _ _ _ Hfile Ek).
Qed.

Lemma with_all_small : forall all z,
  (forall x, In x all -> small_zone x) -> small_zone z -> small_zone (with_all all z).
Proof.
  intros all z Hall [Hs Hm]. split; cbn [with_all settings movers].
  - intros g v H. apply in_app_iff in H. destruct H as [H | H]; [| exact (Hs g v H)].
    apply in_flat_map in H. destruct H as (x & Hx & H).
    exact (proj1 (Hall x Hx) g v H).
  - intros m H. apply in_app_iff in H. destruct H as [H | H]; [| exact (Hm m H)].
    apply in_flat_map in H. destruct H as (x & Hx & H).
    exact (proj2 (Hall x Hx) m H).
Qed.

(** So does a place that a zone has moved. *)
Theorem a_moved_place_fits : forall place all z fine coarse,
  place < too_large -> (forall x, In x all -> small_zone x) -> small_zone z ->
  (-2147483648 < moved place (with_all all z) fine coarse < 2147483647)%Z.
Proof.
  intros place all z fine coarse Hplace Hall Hz.
  destruct (with_all_small all z Hall Hz) as [Hs _].
  assert (G : forall g, (-32768 <= offset (with_all all z) g < 32768)%Z).
  { intros g. unfold offset.
    destruct (said g (settings (with_all all z))) as [v |] eqn:E; [| lia].
    apply signed_small. exact (Hs g v (said_in _ _ _ E)). }
  pose proof (G fine). pose proof (G coarse).
  unfold moved, too_large in *. lia.
Qed.
