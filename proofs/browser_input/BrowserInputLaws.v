(** Whether everything a command pressed in the browser was let go.

    A click, a drag, a key, typed text or a touch presses something and lets it
    go. The SDK does not say so directly: it gives a receipt, throws an error, or
    says nothing. A caller that hears "settled" may go on; one that hears
    "uncertain" must look at the page first, because repeating a press that did
    land does it twice.

    The caller reads the answers and keeps the state this module gives back.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 12. *)

From Stdlib Require Import Bool List PeanoNat String.
Import ListNotations.

(** ---- What one step answered ---- *)

(** The [dialog] member of a receipt. *)
Inductive dialog_member := No_dialog | A_dialog | Not_a_dialog.

Inductive said :=
  | A_receipt (declared : bool) (dialog : dialog_member)
      (** [declared]: every other member is one the SDK declares, once and in
          its declared shape. *)
  | Null
  | Another_value.

Inductive resolution := Transient | Permanent.

(** The gestures that look for their target before they press and never between
    a press and its release. *)
Inductive refusable_gesture := Click | Double_click | Drag_and_drop.

Inductive thrown :=
  | Target_not_resolved (kind : resolution)
  | Another_error.

(** Whether a command stays on the page it named or may go on in one it opened. *)
Inductive reach := Page_scope | Space_scope.

(** One command that presses something. *)
Record pending := {
  generation : string;
  command_id : string;
  page_label : string;
  scope : reach }.

Inductive origin := By_agent | Origin_unknown.

Record page := {
  space : nat;
  label : option string;
  target : string;
  opened : origin }.

(** Whose step a native input window closed. *)
Record binding := {
  of_command : string;
  of_generation : string;
  at_step : nat;
  source : page;
  current : page }.

Section Evidence.

(** A verified native input window, and why one could not be verified. *)
Context {completion why : Type}.
Variable same_completion : completion -> completion -> bool.
Variable binding_of : completion -> binding.

Inductive unreleased :=
  | Receipt_with_dialog
  | Void_answer
  | Undeclared_answer
  | Never_returned
  | Native_window_unconfirmed (reason : why)
  | Conflicting_evidence.

Inductive step_answer :=
  | Receipt_without_dialog
  | Native_window_tail (window : completion)
  | Refused_before_press (kind : resolution)
  | Unreleased (reason : unreleased).

Definition answer_of_said (what : said) : step_answer :=
  match what with
  | A_receipt true No_dialog => Receipt_without_dialog
  | A_receipt true A_dialog => Unreleased Receipt_with_dialog
  | A_receipt true Not_a_dialog => Unreleased Undeclared_answer
  | A_receipt false _ => Unreleased Undeclared_answer
  | Null => Unreleased Void_answer
  | Another_value => Unreleased Undeclared_answer
  end.

Definition answer_of_error (gesture : option refusable_gesture) (error : thrown) : step_answer :=
  match gesture, error with
  | Some Click, Target_not_resolved kind => Refused_before_press kind
  | Some Double_click, Target_not_resolved kind => Refused_before_press kind
  | Some Drag_and_drop, Target_not_resolved kind => Refused_before_press kind
  | Some _, Another_error => Unreleased Never_returned
  | None, _ => Unreleased Never_returned
  end.

(** ---- What the answers of one command say together ---- *)

Inductive evidence :=
  | Receipt_step (index : nat)
  | Window_step (window : completion).

Inductive proof :=
  | Released_by_receipts (steps : list nat)
  | Completed_by_evidence (steps : list evidence).

(** [No_hold]: nothing was pressed. *)
Inductive settled :=
  | No_hold
  | Released (by_ : proof).

Record doubt := { index : nat; answer : unreleased }.

Inductive unconfirmed :=
  | Step_not_released (first : doubt)
  | Held_by_script_report.

Inductive verdict :=
  | Settled (how : settled)
  | Unconfirmed (reason : unconfirmed).

(** Two answers for the same step. Doubt stays, and evidence of two kinds is a
    contradiction. *)
Definition stricter (kept later : step_answer) : step_answer :=
  match kept, later with
  | Unreleased _, _ => kept
  | _, Unreleased _ => later
  | Receipt_without_dialog, Receipt_without_dialog => kept
  | Refused_before_press _, Refused_before_press _ => kept
  | Native_window_tail a, Native_window_tail b =>
      if same_completion a b then kept else Unreleased Conflicting_evidence
  | Receipt_without_dialog, _ => Unreleased Conflicting_evidence
  | Refused_before_press _, _ => Unreleased Conflicting_evidence
  | Native_window_tail _, _ => Unreleased Conflicting_evidence
  end.

Fixpoint put_answer (step : nat) (new : step_answer) (steps : list (nat * step_answer))
    : list (nat * step_answer) :=
  match steps with
  | [] => [(step, new)]
  | (at_, kept) :: rest =>
      if Nat.eqb at_ step then (at_, stricter kept new) :: rest
      else (at_, kept) :: put_answer step new rest
  end.

Definition one_each (answers : list (nat * step_answer)) : list (nat * step_answer) :=
  fold_left (fun steps one => put_answer (fst one) (snd one) steps) answers [].

Definition same_text (a b : option string) : bool :=
  match a, b with
  | Some a, Some b => String.eqb a b
  | None, None => true
  | Some _, None => false
  | None, Some _ => false
  end.

Definition same_origin (a b : origin) : bool :=
  match a, b with
  | By_agent, By_agent => true
  | Origin_unknown, Origin_unknown => true
  | By_agent, Origin_unknown => false
  | Origin_unknown, By_agent => false
  end.

Definition same_page (a b : page) : bool :=
  Nat.eqb (space a) (space b) && same_text (label a) (label b)
  && String.eqb (target a) (target b) && same_origin (opened a) (opened b).

Definition same_command (a b : binding) : bool :=
  String.eqb (of_command a) (of_command b) && String.eqb (of_generation a) (of_generation b)
  && same_page (source a) (source b).

Inductive reading :=
  | Clear (steps : list evidence)
  | Doubtful (first : doubt).

Definition and_then (one : evidence) (rest : reading) : reading :=
  match rest with
  | Clear steps => Clear (one :: steps)
  | Doubtful first => Doubtful first
  end.

(** [before] is the native window read last. *)
Fixpoint read_steps (before : option binding) (steps : list (nat * step_answer)) : reading :=
  match steps with
  | [] => Clear []
  | (step, Receipt_without_dialog) :: rest => and_then (Receipt_step step) (read_steps before rest)
  | (_, Refused_before_press _) :: rest => read_steps before rest
  | (step, Native_window_tail window) :: rest =>
      let whose := binding_of window in
      if Nat.eqb (at_step whose) step
         && match before with
            | None => true
            | Some other => same_command other whose
            end
      then and_then (Window_step window) (read_steps (Some whose) rest)
      else Doubtful {| index := step; answer := Conflicting_evidence |}
  | (step, Unreleased reason) :: _ => Doubtful {| index := step; answer := reason |}
  end.

Fixpoint receipts_only (steps : list evidence) : option (list nat) :=
  match steps with
  | [] => Some []
  | Receipt_step step :: rest =>
      match receipts_only rest with
      | Some receipts => Some (step :: receipts)
      | None => None
      end
  | Window_step _ :: _ => None
  end.

Definition judge (answers : list (nat * step_answer)) : verdict :=
  match read_steps None (one_each answers) with
  | Doubtful first => Unconfirmed (Step_not_released first)
  | Clear [] => Settled No_hold
  | Clear steps =>
      Settled (Released
        (match receipts_only steps with
         | Some receipts => Released_by_receipts receipts
         | None => Completed_by_evidence steps
         end))
  end.

(** A script ran the steps and reports whether it still holds something.
    [failed_step] is the answer of the step it stopped at, when that step
    presses something. *)
Inductive report :=
  | Agreed (what : verdict)
  | Contradicted (reason : unconfirmed).

Definition heard (says_released : bool) (answers : list (nat * step_answer))
    (failed_step : option (nat * step_answer)) : report :=
  match judge (answers ++ match failed_step with Some one => [one] | None => [] end) with
  | Unconfirmed reason => if says_released then Contradicted reason else Agreed (Unconfirmed reason)
  | Settled how =>
      if says_released then Agreed (Settled how)
      else
        match failed_step with
        | Some (_, Refused_before_press _) => Agreed (Settled how)
            (** The script marks a step held before it calls it, and a refusal
                never clears that mark. *)
        | Some (_, Receipt_without_dialog) => Agreed (Unconfirmed Held_by_script_report)
        | Some (_, Native_window_tail _) => Agreed (Unconfirmed Held_by_script_report)
        | Some (_, Unreleased _) => Agreed (Unconfirmed Held_by_script_report)
        | None => Agreed (Unconfirmed Held_by_script_report)
        end
  end.

(** ---- What the connection says about its last input ---- *)

Inductive readiness :=
  | Command_settled
  | Release_uncertain (which : pending).

(** [Pending]: the last command that presses has no settlement, while it runs
    and after it ended without one. *)
Inductive state :=
  | Available (now : readiness)
  | Pending (which : pending) (previous : readiness).

Definition begin_holding (now : state) (which : pending) : state :=
  match now with
  | Available previous => Pending which previous
  | Pending earlier _ => Pending which (Release_uncertain earlier)
  end.

Definition says_settled (now : state) : bool :=
  match now with
  | Available Command_settled => true
  | Available (Release_uncertain _) => false
  | Pending _ _ => false
  end.

Definition windows_of (how : settled) : list completion :=
  match how with
  | No_hold => []
  | Released (Released_by_receipts _) => []
  | Released (Completed_by_evidence steps) =>
      flat_map (fun one => match one with Receipt_step _ => [] | Window_step window => [window] end)
        steps
  end.

(** A window counts for the command it was opened for, in this Space, from the
    page the command named. *)
Definition closes (here : nat) (which : pending) (window : completion) : bool :=
  let whose := binding_of window in
  String.eqb (of_command whose) (command_id which)
  && String.eqb (of_generation whose) (generation which)
  && Nat.eqb (space (source whose)) here
  && same_text (label (source whose)) (Some (page_label which))
  && match scope which with
     | Page_scope => same_page (current whose) (source whose)
     | Space_scope => true
     end.

Inductive settlement :=
  | Now (next : state)
  | Another_input  (** The answer is about a command that is not the last one. *)
  | Not_its_evidence.

Definition settle (here : nat) (now : state) (about : string) (how : settled) : settlement :=
  match now with
  | Available _ => Another_input
  | Pending which previous =>
      if String.eqb (generation which) about then
        match how with
        | No_hold => Now (Available previous)
        | Released _ =>
            if forallb (closes here which) (windows_of how) then Now (Available Command_settled)
            else Not_its_evidence
        end
      else Another_input
  end.

(** ---- Commands one after another ---- *)

Inductive ending :=
  | Never_ran
  | No_answer
  | Answered (answers : list (nat * step_answer)).

Record command := { its : pending; how_it_ended : ending }.

Definition kept_or (before : state) (result : settlement) : state :=
  match result with
  | Now next => next
  | Another_input => before
  | Not_its_evidence => before
  end.

Definition after (here : nat) (now : state) (c : command) : state :=
  let begun := begin_holding now (its c) in
  match how_it_ended c with
  | Never_ran => kept_or begun (settle here begun (generation (its c)) No_hold)
  | No_answer => begun
  | Answered answers =>
      match judge answers with
      | Unconfirmed _ => begun
      | Settled how => kept_or begun (settle here begun (generation (its c)) how)
      end
  end.

Definition at_first : state := Available Command_settled.

(** Whether the command may have pressed anything. *)
Definition pressed (c : command) : bool :=
  match how_it_ended c with
  | Never_ran => false
  | No_answer => true
  | Answered answers =>
      match judge answers with
      | Settled No_hold => false
      | Settled (Released _) => true
      | Unconfirmed _ => true
      end
  end.

Definition last_that_pressed (commands : list command) : option command :=
  fold_left (fun found c => if pressed c then Some c else found) commands None.

(** What is really still down in the browser, by command and step. *)
Variable still_down : string -> nat -> Prop.

(** What the SDK and the native window promise. A receipt without a dialog means
    the whole action ran, and for a touch that the browser handled the event which
    ends it. A refusal means it never pressed. A window means the step it was
    opened for ran to its end. *)
Definition true_of (whose : string) (one : nat * step_answer) : Prop :=
  match snd one with
  | Receipt_without_dialog => ~ still_down whose (fst one)
  | Refused_before_press _ => ~ still_down whose (fst one)
  | Native_window_tail window =>
      ~ still_down (of_generation (binding_of window)) (at_step (binding_of window))
  | Unreleased _ => True
  end.

Definition honest (c : command) : Prop :=
  match how_it_ended c with
  | Never_ran => True
  | No_answer => True
  | Answered answers => Forall (true_of (generation (its c))) answers
  end.

(** ---- One answer for each step ---- *)

Lemma stricter_is_one_of_them : forall kept later,
  stricter kept later = kept \/ stricter kept later = later
  \/ stricter kept later = Unreleased Conflicting_evidence.
Proof.
  intros [|a|k|u] [|b|k'|u']; cbn; auto. destruct (same_completion a b); auto.
Qed.

Lemma stricter_keeps_doubt : forall kept later,
  (exists u, kept = Unreleased u) \/ (exists u, later = Unreleased u) ->
  exists u, stricter kept later = Unreleased u.
Proof.
  intros kept later [[u ->]|[u ->]]; [exists u; reflexivity|].
  destruct kept as [|a|k|u']; cbn; eexists; reflexivity.
Qed.

Lemma stricter_changes_nothing_else : forall kept later,
  stricter kept later = kept \/ exists u, stricter kept later = Unreleased u.
Proof.
  intros [|a|k|u] [|b|k'|u']; cbn; eauto. destruct (same_completion a b); eauto.
Qed.

Definition told (l : list (nat * step_answer)) (one : nat * step_answer) : Prop :=
  In one l \/ exists u, snd one = Unreleased u.

Lemma put_answer_told : forall l steps step new,
  Forall (told l) steps -> told l (step, new) -> Forall (told l) (put_answer step new steps).
Proof.
  intros l steps step new H Hnew. induction steps as [|[at_ kept] rest IH]; cbn.
  - constructor; [exact Hnew | constructor].
  - inversion H as [|? ? Hkept Hrest]; subst.
    destruct (Nat.eqb at_ step) eqn:E; constructor; auto.
    apply Nat.eqb_eq in E. subst at_.
    destruct (stricter_is_one_of_them kept new) as [-> | [-> | ->]];
      [exact Hkept | exact Hnew | right; eexists; reflexivity].
Qed.

Definition put_all (more steps : list (nat * step_answer)) : list (nat * step_answer) :=
  fold_left (fun steps one => put_answer (fst one) (snd one) steps) more steps.

Lemma one_each_told : forall answers, Forall (told answers) (one_each answers).
Proof.
  intros answers.
  assert (A : forall more steps, incl more answers -> Forall (told answers) steps ->
    Forall (told answers) (put_all more steps)).
  { induction more as [|[step new] more IH]; intros steps Hin H; cbn; [exact H|].
    apply IH; [intros x Hx; apply Hin; right; exact Hx|].
    apply put_answer_told; [exact H | left; apply Hin; left; reflexivity]. }
  apply A; [intros x Hx; exact Hx | constructor].
Qed.

Definition there (step : nat) (steps : list (nat * step_answer)) : Prop :=
  exists a, In (step, a) steps.

Lemma put_answer_is_there : forall steps step new, there step (put_answer step new steps).
Proof.
  induction steps as [|[at_ kept] rest IH]; intros step new; cbn.
  - exists new. left. reflexivity.
  - destruct (Nat.eqb at_ step) eqn:E.
    + apply Nat.eqb_eq in E. subst at_. eexists. left. reflexivity.
    + destruct (IH step new) as [a Ha]. exists a. right. exact Ha.
Qed.

Lemma put_answer_leaves : forall steps step new other,
  there other steps -> there other (put_answer step new steps).
Proof.
  induction steps as [|[at_ kept] rest IH]; intros step new other [a Ha]; [destruct Ha|].
  cbn. destruct Ha as [Ha|Ha].
  - injection Ha as -> ->. destruct (Nat.eqb other step); eexists; left; reflexivity.
  - destruct (Nat.eqb at_ step).
    + exists a. right. exact Ha.
    + destruct (IH step new other (ex_intro _ a Ha)) as [b Hb]. exists b. right. exact Hb.
Qed.

Lemma one_each_there : forall answers step a, In (step, a) answers -> there step (one_each answers).
Proof.
  intros answers step a Hin.
  assert (A : forall more steps, there step steps \/ there step more -> there step (put_all more steps)).
  { induction more as [|[at_ new] more IH]; intros steps [H|[b H]]; cbn.
    - exact H.
    - destruct H.
    - apply IH. left. apply put_answer_leaves. exact H.
    - apply IH. destruct H as [H|H].
      + injection H as -> ->. left. apply put_answer_is_there.
      + right. exists b. exact H. }
  apply A. right. exists a. exact Hin.
Qed.

(** ---- What a clear reading shows ---- *)

Definition shown (found : list evidence) (one : nat * step_answer) : Prop :=
  match snd one with
  | Receipt_without_dialog => In (Receipt_step (fst one)) found
  | Refused_before_press _ => True
  | Native_window_tail window =>
      at_step (binding_of window) = fst one /\ In (Window_step window) found
  | Unreleased _ => False
  end.

Lemma shown_more : forall found one new, shown found one -> shown (new :: found) one.
Proof.
  intros found [step [|w|k|u]] new; unfold shown; cbn [snd fst].
  - intros H. right. exact H.
  - intros [E H]. split; [exact E | right; exact H].
  - intros _. exact I.
  - intros H. exact H.
Qed.

Lemma clear_steps : forall steps before found,
  read_steps before steps = Clear found -> Forall (shown found) steps.
Proof.
  induction steps as [|[step a] rest IH]; intros before found; [constructor|].
  destruct a as [|w|k|u]; cbn [read_steps].
  - destruct (read_steps before rest) as [steps|d] eqn:E; cbn [and_then]; intros H;
      [injection H as <- | discriminate H].
    constructor; [left; reflexivity|].
    apply Forall_forall. intros one Hin. apply shown_more.
    exact (proj1 (Forall_forall _ _) (IH _ _ E) one Hin).
  - cbv zeta.
    match goal with |- context [if ?c then _ else _] => destruct c eqn:C end;
      intros H; [|discriminate H]. revert H.
    destruct (read_steps (Some (binding_of w)) rest) as [steps|d] eqn:E; cbn [and_then]; intros H;
      [injection H as <- | discriminate H].
    apply andb_true_iff in C. destruct C as [C _]. apply Nat.eqb_eq in C.
    constructor; [split; [exact C | left; reflexivity]|].
    apply Forall_forall. intros one Hin. apply shown_more.
    exact (proj1 (Forall_forall _ _) (IH _ _ E) one Hin).
  - intros H. constructor; [exact I | exact (IH _ _ H)].
  - intros H. discriminate H.
Qed.

Lemma receipts_only_has_no_window : forall steps receipts window,
  receipts_only steps = Some receipts -> ~ In (Window_step window) steps.
Proof.
  induction steps as [|one rest IH]; intros receipts window H Hin; [exact Hin|].
  destruct one as [step|other]; cbn in H; [|discriminate H].
  destruct (receipts_only rest) as [l|]; [|discriminate H].
  destruct Hin as [X|Hin]; [discriminate X | exact (IH l window eq_refl Hin)].
Qed.

Lemma judged_settled : forall answers how,
  judge answers = Settled how ->
  exists found, read_steps None (one_each answers) = Clear found
    /\ forall window, In (Window_step window) found -> In window (windows_of how).
Proof.
  intros answers how H. unfold judge in H.
  destruct (read_steps None (one_each answers)) as [found|d]; [|discriminate H].
  exists found. split; [reflexivity|]. intros window Hin. revert H.
  destruct (receipts_only found) as [receipts|] eqn:R.
  - destruct (receipts_only_has_no_window _ _ window R Hin).
  - destruct found as [|e found]; [discriminate R|]. intros H. injection H as <-.
    cbn [windows_of]. apply in_flat_map. exists (Window_step window).
    split; [exact Hin | left; reflexivity].
Qed.

Lemma closes_its_generation : forall here which window,
  closes here which window = true -> of_generation (binding_of window) = generation which.
Proof.
  intros here which window. unfold closes. cbv zeta. rewrite !andb_true_iff.
  intros [[[[_ G] _] _] _]. apply String.eqb_eq. exact G.
Qed.

Lemma settled_lets_go : forall answers how here which,
  judge answers = Settled how ->
  forallb (closes here which) (windows_of how) = true ->
  Forall (true_of (generation which)) answers ->
  forall step a, In (step, a) answers -> ~ still_down (generation which) step.
Proof.
  intros answers how here which J C T step a Hin.
  destruct (judged_settled _ _ J) as (found & E & W).
  destruct (one_each_there _ _ _ Hin) as [b Hb].
  pose proof (proj1 (Forall_forall _ _) (clear_steps _ _ _ E) _ Hb) as S.
  assert (B : true_of (generation which) (step, b)).
  { destruct (proj1 (Forall_forall _ _) (one_each_told answers) _ Hb) as [H|[u H]].
    - exact (proj1 (Forall_forall _ _) T _ H).
    - cbn in H. subst b. exact I. }
  unfold shown in S. unfold true_of in B. cbn [snd fst] in S, B.
  destruct b as [|w|k|u]; [exact B | | exact B | destruct S].
  destruct S as [S1 S2]. rewrite S1 in B.
  rewrite (closes_its_generation here which w) in B; [exact B|].
  exact (proj1 (forallb_forall _ _) C w (W w S2)).
Qed.

(** ---- The connection after any number of commands ---- *)

Definition before (now : state) : state :=
  match now with
  | Available _ => now
  | Pending which _ => Available (Release_uncertain which)
  end.

Lemma settle_with_no_hold : forall here now which,
  settle here (begin_holding now which) (generation which) No_hold = Now (before now).
Proof. intros here [r|p r] which; cbn; rewrite String.eqb_refl; reflexivity. Qed.

Lemma settle_with_proof : forall here now which by_,
  settle here (begin_holding now which) (generation which) (Released by_)
  = if forallb (closes here which) (windows_of (Released by_))
    then Now (Available Command_settled) else Not_its_evidence.
Proof.
  intros here [r|p r] which by_; unfold settle, begin_holding; rewrite String.eqb_refl; reflexivity.
Qed.

Definition stands (now : state) (last : option command) : Prop :=
  match now with
  | Available Command_settled =>
      match last with
      | None => True
      | Some c =>
          exists answers, how_it_ended c = Answered answers
            /\ forall step a, In (step, a) answers -> ~ still_down (generation (its c)) step
      end
  | Available (Release_uncertain which) => exists c, last = Some c /\ its c = which
  | Pending which _ => exists c, last = Some c /\ its c = which
  end.

Lemma stands_before : forall now last, stands now last -> stands (before now) last.
Proof. intros [[|p]|p r] last H; exact H. Qed.

Lemma stands_begun : forall now c, stands (begin_holding now (its c)) (Some c).
Proof. intros [r|p r] c; exists c; split; reflexivity. Qed.

Lemma stands_after : forall here now last c,
  stands now last -> honest c -> stands (after here now c) (if pressed c then Some c else last).
Proof.
  intros here now last c H Hc. unfold after, pressed. unfold honest in Hc. cbv zeta.
  destruct (how_it_ended c) as [| |answers] eqn:E.
  - rewrite settle_with_no_hold. apply stands_before. exact H.
  - apply stands_begun.
  - destruct (judge answers) as [[|by_]|why_] eqn:J.
    + rewrite settle_with_no_hold. apply stands_before. exact H.
    + rewrite settle_with_proof.
      destruct (forallb (closes here (its c)) (windows_of (Released by_))) eqn:F.
      * exists answers. split; [exact E | exact (settled_lets_go _ _ _ _ J F Hc)].
      * apply stands_begun.
    + apply stands_begun.
Qed.

(** ---- What a caller can count on ---- *)

(** "Settled" is said only when the last command that pressed something let all
    of it go. *)
Theorem settled_means_everything_was_let_go :
  forall here commands c,
    Forall honest commands ->
    says_settled (fold_left (after here) commands at_first) = true ->
    last_that_pressed commands = Some c ->
    exists answers, how_it_ended c = Answered answers
      /\ forall step a, In (step, a) answers -> ~ still_down (generation (its c)) step.
Proof.
  intros here commands c H Hsays Hlast.
  assert (A : forall more now last, stands now last -> Forall honest more ->
    stands (fold_left (after here) more now)
      (fold_left (fun found c => if pressed c then Some c else found) more last)).
  { induction more as [|one more IH]; intros now last S F; [exact S|].
    inversion F as [|? ? F1 F2]; subst. cbn [fold_left]. apply IH; [|exact F2].
    apply stands_after; assumption. }
  pose proof (A commands at_first None I H) as S. fold (last_that_pressed commands) in S.
  rewrite Hlast in S.
  destruct (fold_left (after here) commands at_first) as [[|p]|p r];
    [exact S | discriminate Hsays | discriminate Hsays].
Qed.

Lemma put_keeps_doubt : forall steps earlier step new first,
  read_steps earlier steps = Doubtful first ->
  exists still, read_steps earlier (put_answer step new steps) = Doubtful still.
Proof.
  induction steps as [|[at_ kept] rest IH]; intros earlier step new first H; [discriminate H|].
  cbn [put_answer]. destruct (Nat.eqb at_ step).
  - destruct (stricter_changes_nothing_else kept new) as [-> | [u ->]];
      [exists first; exact H | eexists; reflexivity].
  - revert H. destruct kept as [|w|k|u]; cbn [read_steps]; cbv zeta.
    + destruct (read_steps earlier rest) as [s|d] eqn:E; intros H; [discriminate H|].
      destruct (IH earlier step new d E) as [d' ->]. eexists. reflexivity.
    + match goal with |- context [if ?c then _ else _] => destruct c end;
        [|intros _; eexists; reflexivity].
      destruct (read_steps (Some (binding_of w)) rest) as [s|d] eqn:E; intros H; [discriminate H|].
      destruct (IH (Some (binding_of w)) step new d E) as [d' ->]. eexists. reflexivity.
    + intros H. exact (IH earlier step new first H).
    + intros _. eexists. reflexivity.
Qed.

Lemma put_all_keeps_doubt : forall more steps first,
  read_steps None steps = Doubtful first ->
  exists still, read_steps None (put_all more steps) = Doubtful still.
Proof.
  induction more as [|[step new] more IH]; intros steps first H; [exists first; exact H|].
  destruct (put_keeps_doubt steps None step new first H) as [d D]. exact (IH _ _ D).
Qed.

Lemma put_doubt : forall steps earlier step u,
  exists first, read_steps earlier (put_answer step (Unreleased u) steps) = Doubtful first.
Proof.
  induction steps as [|[at_ kept] rest IH]; intros earlier step u; [eexists; reflexivity|].
  cbn [put_answer]. destruct (Nat.eqb at_ step).
  - destruct (stricter_keeps_doubt kept (Unreleased u)) as [u' ->];
      [right; exists u; reflexivity | eexists; reflexivity].
  - destruct kept as [|w|k|u']; cbn [read_steps]; cbv zeta.
    + destruct (IH earlier step u) as [d ->]. eexists. reflexivity.
    + match goal with |- context [if ?c then _ else _] => destruct c end;
        [|eexists; reflexivity].
      destruct (IH (Some (binding_of w)) step u) as [d ->]. eexists. reflexivity.
    + apply IH.
    + eexists. reflexivity.
Qed.

Lemma doubt_is_told : forall answers first,
  read_steps None (one_each answers) = Doubtful first ->
  judge answers = Unconfirmed (Step_not_released first).
Proof. intros answers first H. unfold judge. rewrite H. reflexivity. Qed.

Lemma one_each_app : forall answers more, one_each (answers ++ more) = put_all more (one_each answers).
Proof. intros answers more. apply fold_left_app. Qed.

Lemma doubt_anywhere : forall answers step u,
  In (step, Unreleased u) answers -> exists reason, judge answers = Unconfirmed reason.
Proof.
  intros answers step u Hin. destruct (in_split _ _ Hin) as (one & two & ->).
  destruct (put_doubt (one_each one) None step u) as [d D].
  destruct (put_all_keeps_doubt two _ _ D) as [d' D'].
  exists (Step_not_released d'). apply doubt_is_told. rewrite one_each_app. exact D'.
Qed.

(** One step that gave no clean receipt is enough for "uncertain": a dialog cut
    it short, it said nothing, it answered something unknown, or it threw. *)
Theorem a_step_without_a_clean_answer_is_never_settled :
  forall answers step,
    (exists what, what <> A_receipt true No_dialog /\ In (step, answer_of_said what) answers)
    \/ (exists gesture, In (step, answer_of_error gesture Another_error) answers) ->
    exists reason, judge answers = Unconfirmed reason.
Proof.
  intros answers step [(what & Hwhat & Hin)|(gesture & Hin)].
  - destruct what as [[|] [| |]| |]; try (exact (doubt_anywhere _ _ _ Hin)).
    exfalso. apply Hwhat. reflexivity.
  - destruct gesture as [[| |]|]; exact (doubt_anywhere _ _ _ Hin).
Qed.

(** A good answer that comes later does not undo a doubt. *)
Theorem a_later_answer_never_undoes_a_doubt :
  forall answers more reason,
    judge answers = Unconfirmed reason ->
    exists still, judge (answers ++ more) = Unconfirmed still.
Proof.
  intros answers more reason. unfold judge at 1.
  destruct (read_steps None (one_each answers)) as [[|e found]|d] eqn:E; intros H;
    try discriminate H.
  destruct (put_all_keeps_doubt more _ _ E) as [d' D].
  exists (Step_not_released d'). apply doubt_is_told. rewrite one_each_app. exact D.
Qed.

Lemma put_answer_all : forall (P : step_answer -> Prop) steps step new,
  (forall a b, P a -> P b -> P (stricter a b)) ->
  Forall (fun one => P (snd one)) steps -> P new ->
  Forall (fun one => P (snd one)) (put_answer step new steps).
Proof.
  intros P steps step new Hs H Hnew. induction steps as [|[at_ kept] rest IH]; cbn.
  - constructor; [exact Hnew | constructor].
  - inversion H as [|? ? Hkept Hrest]; subst. cbn in Hkept.
    destruct (Nat.eqb at_ step); constructor; auto. cbn. apply Hs; assumption.
Qed.

Lemma one_each_all : forall (P : step_answer -> Prop) answers,
  (forall a b, P a -> P b -> P (stricter a b)) ->
  Forall (fun one => P (snd one)) answers -> Forall (fun one => P (snd one)) (one_each answers).
Proof.
  intros P answers Hs H.
  assert (A : forall more steps, Forall (fun one => P (snd one)) more ->
    Forall (fun one => P (snd one)) steps -> Forall (fun one => P (snd one)) (put_all more steps)).
  { induction more as [|[step new] more IH]; intros steps F G; [exact G|].
    inversion F as [|? ? F1 F2]; subst. apply IH; [exact F2|].
    apply put_answer_all; assumption. }
  apply A; [exact H | constructor].
Qed.

(** An action whose every step gave a clean receipt is settled. *)
Theorem a_clean_action_is_settled :
  forall here now which answers,
    answers <> [] ->
    Forall (fun one => snd one = answer_of_said (A_receipt true No_dialog)) answers ->
    says_settled (after here now {| its := which; how_it_ended := Answered answers |}) = true.
Proof.
  intros here now which answers Hsome H.
  assert (J : exists receipts, judge answers = Settled (Released (Released_by_receipts receipts))).
  { assert (R : forall steps earlier,
      Forall (fun one => snd one = answer_of_said (A_receipt true No_dialog)) steps ->
      exists found, read_steps earlier steps = Clear found
        /\ receipts_only found = Some (map fst steps)).
    { induction steps as [|[step a] rest IH]; intros earlier F; [exists []; split; reflexivity|].
      inversion F as [|? ? F1 F2]; subst. cbn in F1. subst a.
      destruct (IH earlier F2) as (found & E & O).
      exists (Receipt_step step :: found). cbn. rewrite E, O. split; reflexivity. }
    assert (F : Forall (fun one => snd one = answer_of_said (A_receipt true No_dialog))
                  (one_each answers)).
    { apply (one_each_all (fun a => a = answer_of_said (A_receipt true No_dialog)));
        [intros a b -> ->; reflexivity | exact H]. }
    destruct (R _ None F) as (found & E & O).
    destruct answers as [|[step a] rest]; [destruct (Hsome eq_refl)|].
    destruct (one_each_there ((step, a) :: rest) step a (or_introl eq_refl)) as [b Hb].
    unfold judge. rewrite E. destruct found as [|e found].
    - destruct (one_each ((step, a) :: rest)) as [|x xs]; [destruct Hb | discriminate O].
    - rewrite O. eexists. reflexivity. }
  destruct J as [receipts J]. unfold after. cbn [how_it_ended its]. cbv zeta. rewrite J.
  rewrite settle_with_proof. reflexivity.
Qed.

(** A press that the SDK refused before it began leaves everything as it was. *)
Theorem a_refused_press_changes_nothing :
  forall here now which answers,
    Forall (fun one => exists gesture kind,
      snd one = answer_of_error (Some gesture) (Target_not_resolved kind)) answers ->
    says_settled (after here now {| its := which; how_it_ended := Answered answers |})
      = says_settled now.
Proof.
  intros here now which answers H.
  assert (F : Forall (fun one => exists kind, snd one = Refused_before_press kind)
                (one_each answers)).
  { apply (one_each_all (fun a => exists kind, a = Refused_before_press kind)).
    - intros a b [k ->] [k' ->]. exists k. reflexivity.
    - apply Forall_forall. intros one Hin.
      destruct (proj1 (Forall_forall _ _) H one Hin) as (gesture & kind & E).
      exists kind. rewrite E. destruct gesture; reflexivity. }
  assert (J : judge answers = Settled No_hold).
  { unfold judge. induction F as [|[step a] rest [k E] _ IH]; [reflexivity|].
    cbn in E. subst a. cbn [read_steps]. exact IH. }
  unfold after. cbn [how_it_ended its]. cbv zeta. rewrite J, settle_with_no_hold.
  destruct now as [r|p r]; reflexivity.
Qed.

(** An answer about an earlier command says nothing about the last one. *)
Theorem a_late_answer_changes_nothing :
  forall here which previous about how,
    about <> generation which -> settle here (Pending which previous) about how = Another_input.
Proof.
  intros here which previous about how H. unfold settle.
  destruct (String.eqb (generation which) about) eqn:E; [|reflexivity].
  apply String.eqb_eq in E. subst about. destruct (H eq_refl).
Qed.

(** A window opened for another command settles nothing. *)
Theorem a_window_of_another_command_settles_nothing :
  forall here which previous steps window,
    In (Window_step window) steps -> of_generation (binding_of window) <> generation which ->
    settle here (Pending which previous) (generation which) (Released (Completed_by_evidence steps))
      = Not_its_evidence.
Proof.
  intros here which previous steps window Hin H. unfold settle. rewrite String.eqb_refl.
  destruct (forallb (closes here which) (windows_of (Released (Completed_by_evidence steps)))) eqn:F;
    [|reflexivity].
  exfalso. apply H. apply (closes_its_generation here).
  apply (proj1 (forallb_forall _ _) F). unfold windows_of. apply in_flat_map.
  exists (Window_step window). split; [exact Hin | left; reflexivity].
Qed.

(** The script's own word never settles a command: its answers must show it. *)
Theorem the_script_is_not_taken_at_its_word :
  forall says_released answers failed_step how,
    heard says_released answers failed_step = Agreed (Settled how) ->
    judge (answers ++ match failed_step with Some one => [one] | None => [] end) = Settled how.
Proof.
  intros says_released answers failed_step how. unfold heard.
  destruct (judge (answers ++ match failed_step with Some one => [one] | None => [] end))
    as [how'|reason]; destruct says_released; intros H; try discriminate H.
  - injection H as ->. reflexivity.
  - destruct failed_step as [[step [|w|k|u]]|]; try discriminate H. injection H as ->. reflexivity.
Qed.

End Evidence.
