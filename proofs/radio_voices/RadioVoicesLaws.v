(** Who reads a line aloud at a radio station.

    A line is read by one service at a time: a voice service that costs money,
    MASC, a speech model on this machine or the voice of the system. The next
    one is asked only when the one before had no voice for it, and only while
    the line is still wanted. A service in trouble gets a rest first. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

(** ---- Who is there ---- *)

Inductive reader :=
| R_paid                  (** The voice service, with its model for records *)
| R_flash                 (** Its two models for a line that is live *)
| R_turbo
| R_masc
| R_preset                (** A preset voice on this machine *)
| R_engine                (** A speech model that the station registered *)
| R_system.

(** What a station can choose for its conversations. *)
Inductive choice :=
| C_flash
| C_turbo
| C_masc
| C_preset.

(** Who reads for somebody without voices of their own. A station that chose a
    preset pays nobody and sends its lines nowhere. *)
Definition by_default (live : option choice) : list reader :=
  match live with
  | None => [R_paid; R_masc; R_preset; R_system]
  | Some C_flash => [R_flash; R_masc; R_preset; R_system]
  | Some C_turbo => [R_turbo; R_masc; R_preset; R_system]
  | Some C_masc => [R_masc; R_preset; R_system]
  | Some C_preset => [R_preset]
  end.

(** ---- Whose turn it is ---- *)

Inductive turn (A : Type) :=
| T_reads (one : A) (later : list A)
| T_withdrawn
| T_nobody.

Arguments T_reads {A} one later.
Arguments T_withdrawn {A}.
Arguments T_nobody {A}.

Fixpoint first_awake {A : Type} (rests : A -> bool) (left : list A) : turn A :=
  match left with
  | [] => T_nobody
  | one :: later =>
    if rests one then first_awake rests later else T_reads one later
  end.

(** Asked again before each service, with those that are left. *)
Definition next {A : Type} (wanted : bool) (rests : A -> bool) (left : list A)
  : turn A :=
  if wanted then first_awake rests left else T_withdrawn.

Theorem nobody_reads_a_line_that_was_withdrawn :
  forall (A : Type) (rests : A -> bool) (left : list A),
  next false rests left = T_withdrawn.
Proof. reflexivity. Qed.

Theorem the_order_is_kept_and_only_resting_ones_are_passed :
  forall (A : Type) (rests : A -> bool) (left : list A) (wanted : bool)
         (one : A) (later : list A),
  next wanted rests left = T_reads one later ->
  rests one = false /\
  exists passed, left = passed ++ one :: later /\
                 forall other, In other passed -> rests other = true.
Proof.
  intros A rests left wanted one later H.
  unfold next in H.
  destruct wanted; cbv iota in H; [| discriminate H].
  induction left as [| first others IH]; cbn [first_awake] in H.
  - discriminate H.
  - destruct (rests first) eqn:R.
    + destruct (IH H) as [Awake [passed [E Rest]]].
      split; [exact Awake |].
      exists (first :: passed).
      split.
      * rewrite E. reflexivity.
      * intros other [Same | There].
        -- rewrite <- Same. exact R.
        -- exact (Rest other There).
    + injection H as Same Others.
      rewrite <- Same, <- Others.
      split; [exact R |].
      exists [].
      split; [reflexivity |].
      intros other There. destruct There.
Qed.

(** A line stays silent only when it was withdrawn or nobody can read it. *)
Theorem a_wanted_line_is_silent_only_when_everybody_rests :
  forall (A : Type) (rests : A -> bool) (left : list A) (wanted : bool),
  next wanted rests left = T_nobody ->
  wanted = true /\ forall one, In one left -> rests one = true.
Proof.
  intros A rests left wanted H.
  unfold next in H.
  destruct wanted; cbv iota in H; [| discriminate H].
  split; [reflexivity |].
  induction left as [| first others IH]; cbn [first_awake] in H.
  - intros one There. destruct There.
  - destruct (rests first) eqn:R; [| discriminate H].
    intros one [Same | There].
    + rewrite <- Same. exact R.
    + exact (IH H one There).
Qed.

(** ---- What a service without a voice needs ---- *)

(** Why there is no voice. *)
Inductive trouble :=
| N_closed                (** The key, the credit or the service itself *)
| N_told (wait : nat)     (** The same, and the service says how long *)
| N_line                  (** The service does not read this line *)
| N_silent                (** No whole answer in time, while a listener waits *)
| N_slow                  (** The same, when nobody waits *)
| N_program               (** The program that asks for the voice failed *)
| N_here.                 (** There was a voice, and this machine lost it *)

Definition within (shortest longest wait : nat) : nat :=
  Nat.max shortest (Nat.min longest wait).

(** How long to leave the service alone. [usual] is for a service that does not
    say it, and [again] for a program. *)
Definition rest (shortest longest usual again : nat) (why : trouble)
  : option nat :=
  match why with
  | N_closed => Some usual
  | N_told wait => Some (within shortest longest wait)
  | N_silent => Some usual
  | N_program => Some again
  | N_line => None
  | N_slow => None
  | N_here => None
  end.

(** A line that one service refuses does not cost the next line its voice. *)
Theorem a_line_and_this_machine_give_nobody_a_rest :
  forall shortest longest usual again,
  rest shortest longest usual again N_line = None /\
  rest shortest longest usual again N_here = None.
Proof. intros shortest longest usual again. split; reflexivity. Qed.

Theorem no_service_can_ask_for_an_endless_rest :
  forall shortest longest usual again why time,
  shortest <= usual <= longest -> shortest <= again <= longest ->
  rest shortest longest usual again why = Some time ->
  shortest <= time <= longest.
Proof.
  intros shortest longest usual again why time U G H.
  destruct why as [| wait | | | | |]; cbn [rest] in H; try discriminate H;
    injection H as H; rewrite <- H; try exact U; try exact G.
  unfold within. lia.
Qed.

(** ---- The voice of the system ---- *)

Theorem the_voice_of_the_system_is_the_last_resort :
  forall live before_it later,
  by_default live = before_it ++ R_system :: later -> later = [].
Proof.
  intros live before_it later H.
  destruct live as [[] |];
    destruct before_it as [| x1 [| x2 [| x3 [| x4 more]]]];
    cbn [by_default app] in H; try congruence;
    destruct more; cbn [app] in H; congruence.
Qed.

Theorem a_preset_station_asks_nobody_else :
  forall one, In one (by_default (Some C_preset)) -> one = R_preset.
Proof.
  intros one [Same | There].
  - symmetry. exact Same.
  - destruct There.
Qed.

(** A personal route is exclusive. Only a conversation may use the
    station's live model in the absence of such a route. *)
Inductive speech := Personal | Conversation (model : choice) | Ordinary.

Definition route (personal conversation : bool) (live : option choice) : speech :=
  if personal then Personal else
  match live with
  | Some model => if conversation then Conversation model else Ordinary
  | None => Ordinary
  end.

Definition numbered (one : reader) : bool :=
  match one with
  | R_paid | R_flash | R_turbo => true
  | R_masc | R_preset | R_engine | R_system => false
  end.

Definition selected (language profile numbers : bool) : bool :=
  language && profile && numbers.

Definition audible (current measured : bool) : bool := current && measured.

Theorem explicit_routes_exclude_the_default : forall conversation live,
    route true conversation live = Personal.
Proof. reflexivity. Qed.

Theorem a_shared_model_needs_a_conversation :
  forall personal conversation live model,
    route personal conversation live = Conversation model ->
    personal = false /\ conversation = true /\ live = Some model.
Proof.
  intros [] [] [chosen |] model H; simpl in H; try discriminate.
  injection H as H. now subst.
Qed.

Theorem a_number_only_selects_a_service_voice : forall one,
    numbered one = true <-> one = R_paid \/ one = R_flash \/ one = R_turbo.
Proof. destruct one; simpl; split; intros; intuition discriminate. Qed.

Theorem a_recording_keeps_its_speaker_and_measurement :
  forall language profile numbers measured,
    audible (selected language profile numbers) measured = true <->
    language = true /\ profile = true /\ numbers = true /\ measured = true.
Proof. intros. unfold audible, selected. rewrite !andb_true_iff. tauto. Qed.

(** A presenter can pick up only the neighbouring guest in this very
    conversation. Wording and punctuation do not establish a turn. *)
Inductive role := Announcer | Solo | Dialogue.
Inductive timing := Normal | Question | Reply | Backchannel | Pickup | Closing.

Definition presenter (ongoing asks adjacent : bool) : role * timing :=
  if ongoing then
    if adjacent then (Dialogue, if asks then Pickup else Closing)
    else (Dialogue, if asks then Question else Normal)
  else if asks then (Dialogue, Question) else (Solo, Normal).

Theorem only_a_return_can_pick_up_a_guest : forall ongoing asks adjacent,
    snd (presenter ongoing asks adjacent) = Pickup <->
    ongoing = true /\ asks = true /\ adjacent = true.
Proof. intros [] [] []; simpl; intuition congruence. Qed.

Theorem closing_needs_the_answer_next_to_it : forall ongoing asks adjacent,
    snd (presenter ongoing asks adjacent) = Closing <->
    ongoing = true /\ asks = false /\ adjacent = true.
Proof. intros [] [] []; simpl; intuition congruence. Qed.

Theorem an_opening_question_never_closes_the_previous_exchange : forall previous,
    presenter false true previous = (Dialogue, Question).
Proof. reflexivity. Qed.

Theorem only_a_conversation_uses_the_dialogue_voice : forall ongoing asks adjacent,
    fst (presenter ongoing asks adjacent) = Dialogue <->
    ongoing = true \/ asks = true.
Proof. intros [] [] []; simpl; intuition congruence. Qed.
