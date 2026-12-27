(** What a Keeper turn may do after its session read text that someone other
    than the turn's principal wrote.

    The host records, per session, who wrote each piece of text that entered
    it ([identity]). A decision reads that record against the turn's
    [principal] and facts read from the zone, which gives each writer a
    [standing]. It then reads the operator's patch rows ([rule]) and the
    [effect_kind] of the tool the model called, and answers [Run] or [Ask]. Rows
    only add asks.

    Design: docs/rfc/RFC-a-turn-that-read-others-text-asks-before-acting-outward.md
    §3.10. Person ids ([P]), outside ids such as Slack user ids and domains
    ([S]), and Keeper names ([K]) are type parameters; the caller supplies
    their equality. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** * Vocabulary *)

(** Who wrote a piece of text, as the host recorded it where the text
    arrived. Absolute: the record keeps no standing, so the same record reads
    differently under a different principal. *)
Inductive identity (P S : Type) : Type :=
| Slack_account (team : option S) (user : S)
| Discord_account (user : S)
| Masc_person (person : P)
| Operator_console
| Bot_app (app : S)
| Web_domain (domain : S)
| Addon_output (installation output : S)
| Workspace
| Unknown_writer.
Arguments Slack_account {P S} team user.
Arguments Discord_account {P S} user.
Arguments Masc_person {P S} person.
Arguments Operator_console {P S}.
Arguments Bot_app {P S} app.
Arguments Web_domain {P S} domain.
Arguments Addon_output {P S} installation output.
Arguments Workspace {P S}.
Arguments Unknown_writer {P S}.

(** Who put a Discord message up: the account the Keeper itself posts with,
    another app, or an account Discord marks as neither. *)
Inductive poster : Type := This_bot | App | Account.

(** Whom the turn runs for: a verified masc person, the operator of an
    installation without accounts, or nobody. *)
Inductive principal (P : Type) : Type :=
| Person (person : P)
| Operator
| Nobody.
Arguments Person {P} person.
Arguments Operator {P}.
Arguments Nobody {P}.

(** A writer relative to the principal of the turn being decided. *)
Inductive standing : Type :=
| Linked_person
| Guest
| Stranger
| Bot
| Web
| Addon_outside
| Workspace_file
| Unknown.

(** What a tool call does. *)
Inductive effect_kind : Type :=
| Within
| Answers_here
| Posts_elsewhere
| Hands_off
| Persists
| Writes_outside
| Sends_to_network
| Runs_code.

(** What the zone says about one Slack account (team, user): a live link to
    a person, usable or not; an owner's guest grant; nothing; or the zone
    could not be read for it. *)
Inductive account_fact (P : Type) : Type :=
| Linked (owner : P) (usable : bool)
| Admitted_guest
| No_grant
| Not_read.
Arguments Linked {P} owner usable.
Arguments Admitted_guest {P}.
Arguments No_grant {P}.
Arguments Not_read {P}.

(** One [[outside_text]] row of a patch. *)
Record rule (K : Type) : Type := mk_rule {
  rule_keeper : K;
  rule_writers : list standing;
  rule_ask : list effect_kind
}.
Arguments mk_rule {K} rule_keeper rule_writers rule_ask.
Arguments rule_keeper {K} r.
Arguments rule_writers {K} r.
Arguments rule_ask {K} r.

(** The rows of every enabled patch, or the fact that the patch folder or
    some patch file in it could not be read and might have held rows. *)
Inductive rules_state (K : Type) : Type :=
| Rules_read (rules : list (rule K))
| Rules_unread.
Arguments Rules_read {K} rules.
Arguments Rules_unread {K}.

(** The session record, or the fact that it could not be stored. *)
Inductive record_state (P S : Type) : Type :=
| Recorded (writers : list (identity P S))
| Unrecorded.
Arguments Recorded {P S} writers.
Arguments Unrecorded {P S}.

Inductive verdict : Type := Run | Ask.

(** Who answers a call: nobody has to, the judge model may, or only a
    person may. *)
Inductive answerer : Type :=
| No_question
| Asks_judge
| Asks_person.

(** Only a rule requiring a person can replace a live chat wait with a
    question on the Gate. Ordinary chat policy and the judge keep their
    own routes. The absence of a deadline never supplies an answer. *)
Definition queue_chat_review (who : answerer) (bounded : bool) : bool :=
  match who with
  | Asks_person => negb bounded
  | No_question | Asks_judge => false
  end.

(** [answerer_le a b]: [b] is at least as strict as [a]. *)
Definition answerer_le (a b : answerer) : Prop :=
  match a, b with
  | No_question, _ => True
  | Asks_judge, No_question => False
  | Asks_judge, (Asks_judge | Asks_person) => True
  | Asks_person, (No_question | Asks_judge) => False
  | Asks_person, Asks_person => True
  end.

(** A tool the host found in a closed tool-name vocabulary, with its effect
    and the writers of its result, or a name it could not find. *)
Inductive tool_ref (P S : Type) : Type :=
| Known (eff : effect_kind) (writers : list (identity P S))
| Unresolved.
Arguments Known {P S} eff writers.
Arguments Unresolved {P S}.

(** Every way text enters a session. *)
Inductive entry (P S : Type) : Type :=
| Installed                                        (* base prompt, Keeper config, shipped skill *)
| Spoken (writer : identity P S)                   (* the message of a speaker who is not a Keeper *)
| Embedded (writers : list (identity P S))         (* nearby messages and quotes the host put in *)
| Host_signal (answered : list (identity P S))     (* who answered the Asks a signal quotes *)
| Carried_row (stamp : option (list (identity P S)))  (* a queue or store row; [None]: no field *)
| Tool_result (tool : tool_ref P S)
| Native_runtime_start.
Arguments Installed {P S}.
Arguments Spoken {P S} writer.
Arguments Embedded {P S} writers.
Arguments Host_signal {P S} answered.
Arguments Carried_row {P S} stamp.
Arguments Tool_result {P S} tool.
Arguments Native_runtime_start {P S}.

Inductive session_event (P S : Type) : Type :=
| Entered (writers : list (identity P S))
| Compacted
| New_session.
Arguments Entered {P S} writers.
Arguments Compacted {P S}.
Arguments New_session {P S}.

(** Who opened the turn, with what the host verified. *)
Inductive speaker (P : Type) : Type :=
| Dashboard (sender : option P) (accountless : bool)
| Linked_channel_person (person : P)
| Unverified_channel_person
| Agent_session
| Keeper_sender (carried : principal P)
| Autonomous_wake (personal_owner : option P)
| Schedule_tick (carried : principal P)
| Resumed (opened_by : principal P).
Arguments Dashboard {P} sender accountless.
Arguments Linked_channel_person {P} person.
Arguments Unverified_channel_person {P}.
Arguments Agent_session {P}.
Arguments Keeper_sender {P} carried.
Arguments Autonomous_wake {P} personal_owner.
Arguments Schedule_tick {P} carried.
Arguments Resumed {P} opened_by.

(** What the input of a turn says about who spoke. The host reads it when the
    turn opens: the person whom the dashboard route verified, and the person
    whom the link log allows for a chat account. *)
Inductive input_speaker (P : Type) : Type :=
| Owner_spoke (verified : option P) (accountless : bool)
| Account_spoke (allowed : option P)
| Guest_spoke
| Keeper_spoke
| Session_spoke
| Host_woke
| Host_resumed.
Arguments Owner_spoke {P} verified accountless.
Arguments Account_spoke {P} allowed.
Arguments Guest_spoke {P}.
Arguments Keeper_spoke {P}.
Arguments Session_spoke {P}.
Arguments Host_woke {P}.
Arguments Host_resumed {P}.

(** Who may order the Keeper, as the authorization records say it. A console
    names no person, so the records answer for it apart. *)
Record managers (P : Type) := mk_managers {
  person_manages : P -> bool;
  console_manages : bool;
}.
Arguments mk_managers {P} person_manages console_manages.
Arguments person_manages {P} m.
Arguments console_manages {P} m.

(** An approval, bound to the session record and the principal it saw. *)
Record grant (P S : Type) : Type := mk_grant {
  granted_record : list (identity P S);
  granted_principal : principal P
}.
Arguments mk_grant {P S} granted_record granted_principal.
Arguments granted_record {P S} g.
Arguments granted_principal {P S} g.

(** Where an [Ask] goes: the turn's chat approval, or the Keeper Gate queue
    when the turn has none. *)
Inductive route : Type := Proceed | Chat_ask | Gate_park.

(** Which tools a Keeper's runtime lets the model call without the host. *)
Inductive posture : Type := No_client | Native_none | Native_read | Native_full.

Inductive refusal : Type :=
| Unregistered_keeper
| Native_full_keeper
| No_writers
| No_asks
| Asks_inward.

Inductive save_result : Type := Saved | Refused (why : refusal).

(** One patch file's [[outside_text]] table as the reader found it, whatever
    happened to the rest of the patch: the rows of an enabled patch, a patch
    whose accepted [patch] table says it is disabled, or a file or table
    that could not be read. A [patch] table that was refused cannot say the
    patch is disabled: that file reads as [Table_unreadable]. *)
Inductive table_read (K : Type) : Type :=
| Table_rows (rows : list (rule K))
| Table_disabled
| Table_unreadable.
Arguments Table_rows {K} rows.
Arguments Table_disabled {K}.
Arguments Table_unreadable {K}.

(** The patch folder: the tables of its files, or a folder that could not
    be listed. *)
Inductive folder_read (K : Type) : Type :=
| Folder_files (files : list (table_read K))
| Folder_unreadable.
Arguments Folder_files {K} files.
Arguments Folder_unreadable {K}.

(** * Closed equalities *)

Definition standing_eqb (a b : standing) : bool :=
  match a with
  | Linked_person =>
      match b with
      | Linked_person => true
      | Guest | Stranger | Bot | Web | Addon_outside | Workspace_file | Unknown => false
      end
  | Guest =>
      match b with
      | Guest => true
      | Linked_person | Stranger | Bot | Web | Addon_outside | Workspace_file | Unknown => false
      end
  | Stranger =>
      match b with
      | Stranger => true
      | Linked_person | Guest | Bot | Web | Addon_outside | Workspace_file | Unknown => false
      end
  | Bot =>
      match b with
      | Bot => true
      | Linked_person | Guest | Stranger | Web | Addon_outside | Workspace_file | Unknown => false
      end
  | Web =>
      match b with
      | Web => true
      | Linked_person | Guest | Stranger | Bot | Addon_outside | Workspace_file | Unknown => false
      end
  | Addon_outside =>
      match b with
      | Addon_outside => true
      | Linked_person | Guest | Stranger | Bot | Web | Workspace_file | Unknown => false
      end
  | Workspace_file =>
      match b with
      | Workspace_file => true
      | Linked_person | Guest | Stranger | Bot | Web | Addon_outside | Unknown => false
      end
  | Unknown =>
      match b with
      | Unknown => true
      | Linked_person | Guest | Stranger | Bot | Web | Addon_outside | Workspace_file => false
      end
  end.

Lemma standing_eqb_eq : forall a b, standing_eqb a b = true <-> a = b.
Proof. intros [] []; simpl; split; intro H; solve [reflexivity | discriminate H]. Qed.

Definition effect_eqb (a b : effect_kind) : bool :=
  match a with
  | Within =>
      match b with
      | Within => true
      | Answers_here | Posts_elsewhere | Hands_off | Persists | Writes_outside
      | Sends_to_network | Runs_code => false
      end
  | Answers_here =>
      match b with
      | Answers_here => true
      | Within | Posts_elsewhere | Hands_off | Persists | Writes_outside
      | Sends_to_network | Runs_code => false
      end
  | Posts_elsewhere =>
      match b with
      | Posts_elsewhere => true
      | Within | Answers_here | Hands_off | Persists | Writes_outside
      | Sends_to_network | Runs_code => false
      end
  | Hands_off =>
      match b with
      | Hands_off => true
      | Within | Answers_here | Posts_elsewhere | Persists | Writes_outside
      | Sends_to_network | Runs_code => false
      end
  | Persists =>
      match b with
      | Persists => true
      | Within | Answers_here | Posts_elsewhere | Hands_off | Writes_outside
      | Sends_to_network | Runs_code => false
      end
  | Writes_outside =>
      match b with
      | Writes_outside => true
      | Within | Answers_here | Posts_elsewhere | Hands_off | Persists
      | Sends_to_network | Runs_code => false
      end
  | Sends_to_network =>
      match b with
      | Sends_to_network => true
      | Within | Answers_here | Posts_elsewhere | Hands_off | Persists
      | Writes_outside | Runs_code => false
      end
  | Runs_code =>
      match b with
      | Runs_code => true
      | Within | Answers_here | Posts_elsewhere | Hands_off | Persists
      | Writes_outside | Sends_to_network => false
      end
  end.

Lemma effect_eqb_eq : forall a b, effect_eqb a b = true <-> a = b.
Proof. intros [] []; simpl; split; intro H; solve [reflexivity | discriminate H]. Qed.

(** The same tool input can designate another channel when the operator
    changes a binding. Compare the destination the handler resolved as well
    as the kind of action. A failed lookup has no matching destination. *)
Definition target_matches {D : Type} (same : D -> D -> bool)
    (kind : effect_kind) (destination : D) (live : option (effect_kind * D)) : bool :=
  match live with
  | Some (current, target) => effect_eqb kind current && same destination target
  | None => false
  end.

Theorem target_matches_exactly :
  forall (D : Type) (same : D -> D -> bool),
    (forall a b, same a b = true <-> a = b) ->
    forall kind destination live,
      target_matches same kind destination live = true <->
      live = Some (kind, destination).
Proof.
  intros D same Heq kind destination [[current target]|].
  - unfold target_matches. rewrite andb_true_iff, effect_eqb_eq, Heq.
    split.
    + intros [Hkind Htarget]. now subst.
    + intros H. inversion H. now split.
  - split; discriminate.
Qed.

(** An effect that leaves this conversation. *)
Definition outward (e : effect_kind) : bool :=
  match e with
  | Within | Answers_here => false
  | Posts_elsewhere | Hands_off | Persists | Writes_outside | Sends_to_network
  | Runs_code => true
  end.

(** An effect a row may name: every one another person can notice. An answer
    in this conversation asks only where a row names it
    ([an_answer_asks_only_where_a_row_names_it]). *)
Definition askable (e : effect_kind) : bool :=
  match e with
  | Within => false
  | Answers_here | Posts_elsewhere | Hands_off | Persists | Writes_outside
  | Sends_to_network | Runs_code => true
  end.

Lemma outward_askable : forall e, outward e = true -> askable e = true.
Proof. intros [] H; try reflexivity; discriminate H. Qed.

Definition mem_standing (sts : list standing) (w : standing) : bool :=
  existsb (standing_eqb w) sts.

Definition mem_effect (es : list effect_kind) (e : effect_kind) : bool :=
  existsb (effect_eqb e) es.

Section Membership.
  Context {T : Type} (eqb : T -> T -> bool).
  Hypothesis eqb_eq : forall a b, eqb a b = true <-> a = b.

  Lemma existsb_eqb_In : forall x l, existsb (eqb x) l = true <-> In x l.
  Proof.
    intros x l. rewrite existsb_exists. split.
    - intros [y [Hin Hxy]]. apply eqb_eq in Hxy. subst. exact Hin.
    - intros Hin. exists x. split; [exact Hin | apply eqb_eq; reflexivity].
  Qed.
End Membership.

Lemma mem_standing_In : forall sts w, mem_standing sts w = true <-> In w sts.
Proof. intros. apply existsb_eqb_In, standing_eqb_eq. Qed.

Lemma mem_effect_In : forall es e, mem_effect es e = true <-> In e es.
Proof. intros. apply existsb_eqb_In, effect_eqb_eq. Qed.

Lemma existsb_all_false {T : Type} (f : T -> bool) :
  (forall x, f x = false) -> forall l, existsb f l = false.
Proof. intros H l. induction l as [|x l IH]; simpl; [reflexivity|]. rewrite H, IH. reflexivity. Qed.

(** * Decisions *)

Section Model.
  Context {P S K : Type}.
  Variable p_eqb : P -> P -> bool.
  Hypothesis p_eqb_eq : forall a b, p_eqb a b = true <-> a = b.
  Variable s_eqb : S -> S -> bool.
  Hypothesis s_eqb_eq : forall a b, s_eqb a b = true <-> a = b.
  Variable k_eqb : K -> K -> bool.
  Hypothesis k_eqb_eq : forall a b, k_eqb a b = true <-> a = b.
  (** The persons who may order this Keeper, as the authorization records say
      when the host decides. *)
  Variable mgr : managers P.

  Lemma p_eqb_refl : forall x, p_eqb x x = true.
  Proof. intro x. apply p_eqb_eq. reflexivity. Qed.

  Lemma s_eqb_refl : forall x, s_eqb x x = true.
  Proof. intro x. apply s_eqb_eq. reflexivity. Qed.

  Lemma k_eqb_refl : forall x, k_eqb x x = true.
  Proof. intro x. apply k_eqb_eq. reflexivity. Qed.

  Definition opt_eqb (a b : option S) : bool :=
    match a with
    | Some x => match b with Some y => s_eqb x y | None => false end
    | None => match b with Some _ => false | None => true end
    end.

  Lemma opt_eqb_eq : forall a b, opt_eqb a b = true <-> a = b.
  Proof.
    intros [x|] [y|]; simpl; split; intro H; try discriminate H; try reflexivity.
    - apply s_eqb_eq in H. subst. reflexivity.
    - injection H as ->. apply s_eqb_refl.
  Qed.

  Lemma opt_eqb_refl : forall x, opt_eqb x x = true.
  Proof. intro x. apply opt_eqb_eq. reflexivity. Qed.

  Definition identity_eqb (a b : identity P S) : bool :=
    match a with
    | Slack_account t u =>
        match b with
        | Slack_account t' u' => opt_eqb t t' && s_eqb u u'
        | Discord_account _ | Masc_person _ | Operator_console | Bot_app _ | Web_domain _
        | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Discord_account u =>
        match b with
        | Discord_account u' => s_eqb u u'
        | Slack_account _ _ | Masc_person _ | Operator_console | Bot_app _ | Web_domain _
        | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Masc_person p =>
        match b with
        | Masc_person p' => p_eqb p p'
        | Slack_account _ _ | Discord_account _ | Operator_console | Bot_app _ | Web_domain _
        | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Operator_console =>
        match b with
        | Operator_console => true
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Bot_app _ | Web_domain _
        | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Bot_app a1 =>
        match b with
        | Bot_app a2 => s_eqb a1 a2
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Operator_console
        | Web_domain _ | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Web_domain d =>
        match b with
        | Web_domain d' => s_eqb d d'
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
        | Addon_output _ _ | Workspace | Unknown_writer => false
        end
    | Addon_output pk o =>
        match b with
        | Addon_output pk' o' => s_eqb pk pk' && s_eqb o o'
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
        | Web_domain _ | Workspace | Unknown_writer => false
        end
    | Workspace =>
        match b with
        | Workspace => true
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
        | Web_domain _ | Addon_output _ _ | Unknown_writer => false
        end
    | Unknown_writer =>
        match b with
        | Unknown_writer => true
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
        | Web_domain _ | Addon_output _ _ | Workspace => false
        end
    end.

  Lemma identity_eqb_eq : forall a b, identity_eqb a b = true <-> a = b.
  Proof.
    intros a b; destruct a; destruct b; simpl; split; intro H;
      try discriminate H; try reflexivity.
    all: try (injection H; intros; subst;
              rewrite ?s_eqb_refl, ?p_eqb_refl, ?opt_eqb_refl; reflexivity).
    all: repeat match goal with
                | H : _ && _ = true |- _ => apply andb_prop in H; destruct H
                end.
    all: repeat match goal with
                | H : s_eqb _ _ = true |- _ => apply s_eqb_eq in H
                | H : p_eqb _ _ = true |- _ => apply p_eqb_eq in H
                | H : opt_eqb _ _ = true |- _ => apply opt_eqb_eq in H
                end.
    all: subst; reflexivity.
  Qed.

  Definition mem_identity (ids : list (identity P S)) (i : identity P S) : bool :=
    existsb (identity_eqb i) ids.

  Lemma mem_identity_In : forall ids i, mem_identity ids i = true <-> In i ids.
  Proof. intros. apply existsb_eqb_In, identity_eqb_eq. Qed.

  Definition principal_eqb (a b : principal P) : bool :=
    match a with
    | Person p => match b with Person q => p_eqb p q | Operator | Nobody => false end
    | Operator => match b with Operator => true | Person _ | Nobody => false end
    | Nobody => match b with Nobody => true | Person _ | Operator => false end
    end.

  Lemma principal_eqb_eq : forall a b, principal_eqb a b = true <-> a = b.
  Proof.
    intros [p| |] [q| |]; simpl; split; intro H; try discriminate H; try reflexivity.
    - apply p_eqb_eq in H. subst. reflexivity.
    - injection H as ->. apply p_eqb_refl.
  Qed.

  Lemma principal_eqb_refl : forall x, principal_eqb x x = true.
  Proof. intro x. apply principal_eqb_eq. reflexivity. Qed.

  (** ** Standing *)

  (** The identity is the principal: their masc person, a Slack account
      whose live and usable link points at them, or the console of an
      installation without accounts when the operator is the principal.
      [Nobody] owns no identity. *)
  Definition same_as (fact : S -> S -> account_fact P) (pr : principal P)
      (i : identity P S) : bool :=
    match i with
    | Masc_person q =>
        match pr with Person p => p_eqb p q | Operator | Nobody => false end
    | Slack_account None _ => false
    | Slack_account (Some t) u =>
        match pr with
        | Person p =>
            match fact t u with
            | Linked q true => p_eqb p q
            | Linked _ false | Admitted_guest | No_grant | Not_read => false
            end
        | Operator | Nobody => false
        end
    | Operator_console =>
        match pr with Operator => true | Person _ | Nobody => false end
    | Discord_account _ | Bot_app _ | Web_domain _ | Addon_output _ _ | Workspace
    | Unknown_writer => false
    end.

  (** Who may order this Keeper: a masc person the records name, a Slack
      account whose live and usable link points at one, or the console where
      the records say it does. *)
  Definition operator_identity (who : managers P) (fact : S -> S -> account_fact P)
      (i : identity P S) : bool :=
    match i with
    | Operator_console => console_manages who
    | Masc_person q => person_manages who q
    | Slack_account (Some t) u =>
        match fact t u with
        | Linked q true => person_manages who q
        | Linked _ false | Admitted_guest | No_grant | Not_read => false
        end
    | Slack_account None _ | Discord_account _ | Bot_app _ | Web_domain _ | Addon_output _ _
    | Workspace | Unknown_writer => false
    end.

  (** The words of the principal, or of a person who may order this Keeper.
      A turn nobody opened has no principal, but its Keeper still has
      managers: who speaks now and whose words these are are two questions. *)
  Definition own_words (fact : S -> S -> account_fact P) (pr : principal P)
      (i : identity P S) : bool :=
    same_as fact pr i || operator_identity mgr fact i.

  (** [None]: the principal or a manager wrote it. A Slack account with no team cannot be
      looked up, so it is [Unknown]; masc has no Discord account link. *)
  Definition standing_of (fact : S -> S -> account_fact P) (pr : principal P)
      (i : identity P S) : option standing :=
    if own_words fact pr i then None
    else
      Some
        match i with
        | Slack_account None _ => Unknown
        | Slack_account (Some t) u =>
            match fact t u with
            | Linked _ true => Linked_person
            | Linked _ false => Stranger
            | Admitted_guest => Guest
            | No_grant => Stranger
            | Not_read => Unknown
            end
        | Discord_account _ => Stranger
        | Masc_person _ => Linked_person
        | Operator_console => Linked_person
        | Bot_app _ => Bot
        | Web_domain _ => Web
        | Addon_output _ _ => Addon_outside
        | Workspace => Workspace_file
        | Unknown_writer => Unknown
        end.

  Fixpoint standings (fact : S -> S -> account_fact P) (pr : principal P)
      (ids : list (identity P S)) : list standing :=
    match ids with
    | [] => []
    | i :: rest =>
        match standing_of fact pr i with
        | Some s => s :: standings fact pr rest
        | None => standings fact pr rest
        end
    end.

  Lemma standings_In : forall fact pr ids s,
      In s (standings fact pr ids) <->
      exists i, In i ids /\ standing_of fact pr i = Some s.
  Proof.
    intros fact pr ids s. induction ids as [|i rest IH]; simpl.
    - split; [intros [] | intros [i [[] _]]].
    - destruct (standing_of fact pr i) as [t|] eqn:E; simpl.
      + rewrite IH. split.
        * intros [Ht | [j [Hj Hs]]].
          -- subst t. exists i. split; [left; reflexivity | exact E].
          -- exists j. split; [right; exact Hj | exact Hs].
        * intros [j [[Hj | Hj] Hs]].
          -- subst j. left. congruence.
          -- right. exists j. split; [exact Hj | exact Hs].
      + rewrite IH. split.
        * intros [j [Hj Hs]]. exists j. split; [right; exact Hj | exact Hs].
        * intros [j [[Hj | Hj] Hs]].
          -- subst j. congruence.
          -- exists j. split; [exact Hj | exact Hs].
  Qed.

  Lemma standings_incl : forall fact pr ids ids',
      incl ids ids' -> incl (standings fact pr ids) (standings fact pr ids').
  Proof.
    intros fact pr ids ids' H s Hs. apply standings_In in Hs.
    destruct Hs as [i [Hi Hsi]]. apply standings_In.
    exists i. split; [apply H; exact Hi | exact Hsi].
  Qed.

  (** ** The decision *)

  Definition rules_for (k : K) (rs : list (rule K)) : list (rule K) :=
    filter (fun r => k_eqb (rule_keeper r) k) rs.

  Definition rule_matches (sts : list standing) (e : effect_kind) (r : rule K) : bool :=
    existsb (mem_standing sts) (rule_writers r) && mem_effect (rule_ask r) e.

  Definition rule_asks (e : effect_kind) (r : rule K) : bool :=
    mem_effect (rule_ask r) e.

  (** Unread rows ask before every outward effect of a session that holds a
      writer with a standing, or whose record is missing; they hold no answer
      in this conversation. A missing record asks only what Keeper [k]'s rows
      ask, whatever their writers. *)
  Definition decide (k : K) (rules : rules_state K) (record : record_state P S)
      (fact : S -> S -> account_fact P) (pr : principal P) (e : effect_kind) : verdict :=
    match rules with
    | Rules_unread =>
        if outward e then
          match record with
          | Unrecorded => Ask
          | Recorded ids =>
              match standings fact pr ids with [] => Run | _ :: _ => Ask end
          end
        else Run
    | Rules_read rs =>
        if askable e then
          match record with
          | Unrecorded =>
              if existsb (rule_asks e) (rules_for k rs) then Ask else Run
          | Recorded ids =>
              if existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)
              then Ask else Run
          end
        else Run
    end.

  Lemma rules_for_In : forall k rs r, In r (rules_for k rs) <-> In r rs /\ rule_keeper r = k.
  Proof.
    intros k rs r. unfold rules_for. rewrite filter_In. split.
    - intros [Hr Hk]. apply k_eqb_eq in Hk. split; assumption.
    - intros [Hr Hk]. split; [exact Hr | apply k_eqb_eq; exact Hk].
  Qed.

  Lemma rule_matches_nil : forall e r, rule_matches [] e r = false.
  Proof.
    intros e r. unfold rule_matches.
    rewrite (existsb_all_false (mem_standing []) (fun _ => eq_refl)). reflexivity.
  Qed.

  Lemma rule_matches_incl : forall sts sts' e r,
      incl sts sts' -> rule_matches sts e r = true -> rule_matches sts' e r = true.
  Proof.
    unfold rule_matches. intros sts sts' e r Hi H.
    apply andb_prop in H. destruct H as [Hw He].
    rewrite He, andb_true_r. apply existsb_exists in Hw. destruct Hw as [w [Hin Hm]].
    apply existsb_exists. exists w. split; [exact Hin|].
    apply mem_standing_In. apply Hi. apply mem_standing_In. exact Hm.
  Qed.

  Lemma rules_for_incl : forall k rs rs', incl rs rs' -> incl (rules_for k rs) (rules_for k rs').
  Proof.
    intros k rs rs' H r Hr. apply rules_for_In in Hr. apply rules_for_In.
    destruct Hr as [Hr Hk]. split; [apply H; exact Hr | exact Hk].
  Qed.

  (** L1. A row is kept: a writer it names in a session of its Keeper makes
      every effect it names ask, an answer in this conversation too. *)
  Theorem rule_is_enforced :
    forall k rs ids fact pr e r w,
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In w (standings fact pr ids) ->
      In e (rule_ask r) -> askable e = true ->
      decide k (Rules_read rs) (Recorded ids) fact pr e = Ask.
  Proof.
    intros k rs ids fact pr e r w Hr Hk Hw Hs He Ho.
    unfold decide. rewrite Ho.
    assert (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs) = true) as Hx.
    { apply existsb_exists. exists r. split.
      - apply rules_for_In. split; [exact Hr | exact Hk].
      - unfold rule_matches. apply andb_true_intro. split.
        + apply existsb_exists. exists w. split; [exact Hw | apply mem_standing_In; exact Hs].
        + apply mem_effect_In. exact He. }
    rewrite Hx. reflexivity.
  Qed.

  (** L2. Every [Ask] has a reason: a matching row, a row of this Keeper
      when the record is missing, or rows that could not be read. *)
  Theorem ask_has_a_reason :
    forall k rules record fact pr e,
      decide k rules record fact pr e = Ask ->
      askable e = true /\
      ( (exists rs ids r, rules = Rules_read rs /\ record = Recorded ids /\
           In r (rules_for k rs) /\ rule_matches (standings fact pr ids) e r = true)
      \/ (exists rs r, rules = Rules_read rs /\ record = Unrecorded /\
           In r (rules_for k rs) /\ In e (rule_ask r))
      \/ (rules = Rules_unread /\ outward e = true /\
           (record = Unrecorded \/
            exists ids, record = Recorded ids /\ standings fact pr ids <> []))).
  Proof.
    intros k rules record fact pr e H. unfold decide in H.
    destruct rules as [rs|].
    - destruct (askable e) eqn:Ho; [|discriminate H]. split; [reflexivity|].
      destruct record as [ids|].
      + left. destruct (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)) eqn:Ex;
          [|discriminate H].
        apply existsb_exists in Ex. destruct Ex as [r [Hin Hm]].
        exists rs, ids, r. split; [reflexivity|]. split; [reflexivity|]. split; assumption.
      + right; left. destruct (existsb (rule_asks e) (rules_for k rs)) eqn:Ex; [|discriminate H].
        apply existsb_exists in Ex. destruct Ex as [r [Hin Hm]].
        exists rs, r. split; [reflexivity|]. split; [reflexivity|]. split; [exact Hin|].
        apply mem_effect_In. exact Hm.
    - destruct (outward e) eqn:Ho; [|discriminate H]. split; [exact (outward_askable e Ho)|].
      right; right. split; [reflexivity|]. split; [reflexivity|].
      destruct record as [ids|]; [right|left; reflexivity].
      exists ids. split; [reflexivity|].
      destruct (standings fact pr ids); [discriminate H | discriminate].
  Qed.

  (** L3. A Keeper without rows runs as before, whatever its record. *)
  Theorem no_rows_run :
    forall k rs record fact pr e,
      rules_for k rs = [] -> decide k (Rules_read rs) record fact pr e = Run.
  Proof.
    intros k rs record fact pr e H. unfold decide. rewrite H.
    destruct (askable e); [destruct record; reflexivity | reflexivity].
  Qed.

  (** L4. A session that holds only the principal's own text runs. *)
  Theorem own_text_runs :
    forall k rules ids fact pr e,
      standings fact pr ids = [] -> decide k rules (Recorded ids) fact pr e = Run.
  Proof.
    intros k rules ids fact pr e H. unfold decide. rewrite H.
    destruct rules as [rs|]; [|destruct (outward e); reflexivity].
    rewrite (existsb_all_false _ (rule_matches_nil e)). destruct (askable e); reflexivity.
  Qed.

  (** L5. Reading never asks. *)
  Theorem reading_runs :
    forall k rules record fact pr, decide k rules record fact pr Within = Run.
  Proof. intros k [rs|] record fact pr; reflexivity. Qed.

  (** L5. An answer in this conversation asks only where a row of this Keeper
      names it: rows that name none, and rows that could not be read, let it
      run. *)
  Theorem an_answer_asks_only_where_a_row_names_it :
    forall k rules record fact pr,
      decide k rules record fact pr Answers_here = Ask ->
      exists rs r, rules = Rules_read rs /\ In r (rules_for k rs) /\
        In Answers_here (rule_ask r).
  Proof.
    intros k rules record fact pr H. apply ask_has_a_reason in H.
    destruct H as [_ [[rs [ids [r [Hr [_ [Hin Hm]]]]]] | [[rs [r [Hr [_ [Hin Ha]]]]] | [_ [Ho _]]]]].
    - exists rs, r. split; [exact Hr|]. split; [exact Hin|].
      unfold rule_matches in Hm. apply andb_prop in Hm. destruct Hm as [_ Ha].
      apply mem_effect_In. exact Ha.
    - exists rs, r. split; [exact Hr|]. split; [exact Hin | exact Ha].
    - discriminate Ho.
  Qed.

  (** L6. More writers only add asks. *)
  Theorem more_writers_only_add_asks :
    forall k rules ids ids' fact pr e,
      incl ids ids' ->
      decide k rules (Recorded ids) fact pr e = Ask ->
      decide k rules (Recorded ids') fact pr e = Ask.
  Proof.
    intros k rules ids ids' fact pr e Hi H. unfold decide in *.
    destruct rules as [rs|].
    - destruct (askable e); [|discriminate H].
      destruct (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)) eqn:E;
        [|discriminate H].
      apply existsb_exists in E. destruct E as [r [Hr Hm]].
      assert (existsb (rule_matches (standings fact pr ids') e) (rules_for k rs) = true) as ->;
        [|reflexivity].
      apply existsb_exists. exists r. split; [exact Hr|].
      apply (rule_matches_incl (standings fact pr ids)); [apply standings_incl; exact Hi | exact Hm].
    - destruct (outward e); [|discriminate H].
      destruct (standings fact pr ids) as [|s l] eqn:E; [discriminate H|].
      assert (In s (standings fact pr ids')) as Hs.
      { apply (standings_incl fact pr ids ids' Hi). rewrite E. left. reflexivity. }
      destruct (standings fact pr ids') as [|s' l'] eqn:E'; [|reflexivity].
      exfalso. rewrite ?E' in Hs. exact Hs.
  Qed.

  (** L6. More rows only add asks. *)
  Theorem more_rows_only_add_asks :
    forall k rs rs' record fact pr e,
      incl rs rs' ->
      decide k (Rules_read rs) record fact pr e = Ask ->
      decide k (Rules_read rs') record fact pr e = Ask.
  Proof.
    intros k rs rs' record fact pr e Hi H. unfold decide in *.
    destruct (askable e); [|discriminate H].
    destruct record as [ids|].
    - destruct (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)) eqn:E;
        [|discriminate H].
      apply existsb_exists in E. destruct E as [r [Hr Hm]].
      assert (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs') = true) as ->;
        [|reflexivity].
      apply existsb_exists. exists r. split; [apply (rules_for_incl k rs rs' Hi); exact Hr | exact Hm].
    - destruct (existsb (rule_asks e) (rules_for k rs)) eqn:E; [|discriminate H].
      apply existsb_exists in E. destruct E as [r [Hr Hm]].
      assert (existsb (rule_asks e) (rules_for k rs') = true) as -> ; [|reflexivity].
      apply existsb_exists. exists r. split; [apply (rules_for_incl k rs rs' Hi); exact Hr | exact Hm].
  Qed.

  (** L6. Rows that could not be read ask at least what readable rows ask
      before an outward effect. *)
  Theorem unread_rows_ask_at_least :
    forall k rs record fact pr e,
      outward e = true ->
      decide k (Rules_read rs) record fact pr e = Ask ->
      decide k Rules_unread record fact pr e = Ask.
  Proof.
    intros k rs record fact pr e Ho H. unfold decide in *.
    rewrite (outward_askable e Ho) in H. rewrite Ho.
    destruct record as [ids|]; [|reflexivity].
    destruct (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)) eqn:E;
      [|discriminate H].
    apply existsb_exists in E. destruct E as [r [_ Hm]].
    unfold rule_matches in Hm. apply andb_prop in Hm. destruct Hm as [Hw _].
    apply existsb_exists in Hw. destruct Hw as [w [_ Hmem]]. apply mem_standing_In in Hmem.
    destruct (standings fact pr ids) as [|s l] eqn:Es; [|reflexivity].
    exfalso. rewrite ?Es in Hmem. exact Hmem.
  Qed.

  (** L6. A record that could not be stored asks at least what the stored
      record asks. *)
  Theorem unrecorded_asks_at_least :
    forall k rules ids fact pr e,
      decide k rules (Recorded ids) fact pr e = Ask ->
      decide k rules Unrecorded fact pr e = Ask.
  Proof.
    intros k rules ids fact pr e H. unfold decide in *.
    destruct rules as [rs|]; [|destruct (outward e); [reflexivity | exact H]].
    destruct (askable e); [|discriminate H].
    destruct (existsb (rule_matches (standings fact pr ids) e) (rules_for k rs)) eqn:E;
      [|discriminate H].
    apply existsb_exists in E. destruct E as [r [Hr Hm]].
    assert (existsb (rule_asks e) (rules_for k rs) = true) as ->; [|reflexivity].
    apply existsb_exists. exists r. split; [exact Hr|].
    unfold rule_matches in Hm. apply andb_prop in Hm. destruct Hm as [_ Ha].
    unfold rule_asks. exact Ha.
  Qed.

  (** ** Who answers *)

  (** A Slack account whose standing could not be looked up: its workspace is
      missing, or the accounts were not read. It may match any row. *)
  Definition unread_account (fact : S -> S -> account_fact P) (pr : principal P)
      (i : identity P S) : bool :=
    negb (same_as fact pr i) &&
    match i with
    | Slack_account None _ => true
    | Slack_account (Some t) u =>
        match fact t u with
        | Not_read => true
        | Linked _ _ | Admitted_guest | No_grant => false
        end
    | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
    | Web_domain _ | Addon_output _ _ | Workspace | Unknown_writer => false
    end.

  (** Rows or a record that could not be read leave the question to a person.
      An account that could not be read does not: its text is one more
      source, and the judge model is told only the kinds of the sources. *)
  Definition needs_person (rules : rules_state K) (record : record_state P S) : bool :=
    match rules, record with
    | Rules_read _, Recorded _ => false
    | Rules_read _, Unrecorded => true
    | Rules_unread, Recorded _ => true
    | Rules_unread, Unrecorded => true
    end.

  (** An account that could not be read may match any row, so the effects
      Keeper [k]'s rows name ask, as with a missing record. *)
  Definition unread_account_asks (k : K) (rules : rules_state K)
      (record : record_state P S) (fact : S -> S -> account_fact P)
      (pr : principal P) (e : effect_kind) : bool :=
    askable e &&
    match rules, record with
    | Rules_read rs, Recorded ids =>
        existsb (unread_account fact pr) ids && existsb (rule_asks e) (rules_for k rs)
    | Rules_read _, Unrecorded => false
    | Rules_unread, Recorded _ => false
    | Rules_unread, Unrecorded => false
    end.

  (** [judge_on] says that the judge model may answer in this turn: the
      operator's approval mode lets it, and no guest opened the turn. *)
  Definition answered_by (judge_on : bool) (k : K) (rules : rules_state K)
      (record : record_state P S) (fact : S -> S -> account_fact P)
      (pr : principal P) (e : effect_kind) : answerer :=
    if unread_account_asks k rules record fact pr e then
      if judge_on then Asks_judge else Asks_person
    else
      match decide k rules record fact pr e with
      | Run => No_question
      | Ask =>
          if needs_person rules record then Asks_person
          else if judge_on then Asks_judge else Asks_person
      end.

  Lemma unread_account_incl : forall fact pr ids ids',
      incl ids ids' ->
      existsb (unread_account fact pr) ids = true ->
      existsb (unread_account fact pr) ids' = true.
  Proof.
    intros fact pr ids ids' Hi H. apply existsb_exists in H. destruct H as [i [Hin Hu]].
    apply existsb_exists. exists i. split; [apply Hi; exact Hin | exact Hu].
  Qed.

  Lemma rule_asks_incl : forall k rs rs' e,
      incl rs rs' ->
      existsb (rule_asks e) (rules_for k rs) = true ->
      existsb (rule_asks e) (rules_for k rs') = true.
  Proof.
    intros k rs rs' e Hi H. apply existsb_exists in H. destruct H as [r [Hr Ha]].
    apply existsb_exists. exists r.
    split; [apply (rules_for_incl k rs rs' Hi); exact Hr | exact Ha].
  Qed.

  (** L18. No question is dropped: every call [decide] holds has someone who
      answers it, and a call it lets run is asked about only for an account
      that could not be read. *)
  Theorem no_question_iff_run :
    forall j k rules record fact pr e,
      answered_by j k rules record fact pr e = No_question
      <-> decide k rules record fact pr e = Run
          /\ unread_account_asks k rules record fact pr e = false.
  Proof.
    intros j k rules record fact pr e. unfold answered_by.
    destruct (unread_account_asks k rules record fact pr e).
    - destruct j; (split; [discriminate | intros [_ H]; discriminate H]).
    - destruct (decide k rules record fact pr e).
      + split; [intros _; split; reflexivity | reflexivity].
      + destruct (needs_person rules record), j;
          (split; [discriminate | intros [H _]; discriminate H]).
  Qed.

  (** L18. An account that could not be read never opens an effect the
      Keeper's rows name. Who answers is settled as for any other writer. *)
  Theorem an_unread_account_is_asked_about :
    forall j k rs r ids i fact pr e,
      In i ids -> unread_account fact pr i = true ->
      In r rs -> rule_keeper r = k -> rule_asks e r = true -> askable e = true ->
      answered_by j k (Rules_read rs) (Recorded ids) fact pr e =
        if j then Asks_judge else Asks_person.
  Proof.
    intros j k rs r ids i fact pr e Hi Hu Hr Hk Ha Ho.
    unfold answered_by, unread_account_asks. rewrite Ho.
    assert (existsb (unread_account fact pr) ids = true) as ->
      by (apply existsb_exists; exists i; split; assumption).
    assert (existsb (rule_asks e) (rules_for k rs) = true) as ->
      by (apply existsb_exists; exists r;
          split; [apply rules_for_In; split; assumption | exact Ha]).
    reflexivity.
  Qed.

  (** L18. Every question of a turn the judge may not answer in, such as one
      a guest opened, is answered by a person. *)
  Theorem a_turn_closed_to_the_judge_is_left_to_a_person :
    forall k rules record fact pr e,
      decide k rules record fact pr e = Ask ->
      answered_by false k rules record fact pr e = Asks_person.
  Proof.
    intros k rules record fact pr e Ha. unfold answered_by. rewrite Ha.
    destruct (unread_account_asks k rules record fact pr e); [reflexivity|].
    destruct (needs_person rules record); reflexivity.
  Qed.

  (** L18. The judge answers exactly the questions of a turn it may answer in
      whose rows and record were read. Whose words the session holds, a
      guest's, a stranger's or an account's that could not be read, does not
      change who answers. *)
  Theorem the_judge_answers_exactly_readable_state :
    forall j k rules record fact pr e,
      answered_by j k rules record fact pr e = Asks_judge
      <-> j = true /\ answered_by j k rules record fact pr e <> No_question /\
          exists rs ids, rules = Rules_read rs /\ record = Recorded ids.
  Proof.
    intros j k rules record fact pr e. unfold answered_by.
    destruct rules as [rs|], record as [ids|]; cbn [needs_person];
      [|unfold unread_account_asks; rewrite andb_false_r..].
    - destruct (unread_account_asks k (Rules_read rs) (Recorded ids) fact pr e);
        [|destruct (decide k (Rules_read rs) (Recorded ids) fact pr e)];
        destruct j;
        (split;
         [ intro H; first
             [ discriminate H
             | split; [reflexivity|]; split; [discriminate|];
               exists rs, ids; split; reflexivity ]
         | intros [Hj [Hn _]];
           first [discriminate Hj | reflexivity | contradiction (Hn eq_refl)] ]).
    - destruct (decide k (Rules_read rs) Unrecorded fact pr e);
        (split; [discriminate | intros [_ [_ [? [? [_ H]]]]]; discriminate H]).
    - destruct (decide k Rules_unread (Recorded ids) fact pr e);
        (split; [discriminate | intros [_ [_ [? [? [H _]]]]]; discriminate H]).
    - destruct (decide k Rules_unread Unrecorded fact pr e);
        (split; [discriminate | intros [_ [_ [? [? [H _]]]]]; discriminate H]).
  Qed.

  (** L18. A writer that enters after the question was put can only make the
      answerer stricter. *)
  Theorem more_writers_never_relax_the_answerer :
    forall j k rules ids ids' fact pr e,
      incl ids ids' ->
      answerer_le (answered_by j k rules (Recorded ids) fact pr e)
                  (answered_by j k rules (Recorded ids') fact pr e).
  Proof.
    intros j k rules ids ids' fact pr e Hi. unfold answered_by.
    destruct (unread_account_asks k rules (Recorded ids) fact pr e) eqn:Eu.
    - assert (unread_account_asks k rules (Recorded ids') fact pr e = true) as ->;
        [|destruct j; exact I].
      unfold unread_account_asks in *. apply andb_prop in Eu. destruct Eu as [Eo Eu].
      rewrite Eo. destruct rules as [rs|]; [|discriminate Eu].
      apply andb_prop in Eu. destruct Eu as [Ea Er].
      rewrite (unread_account_incl fact pr ids ids' Hi Ea), Er. reflexivity.
    - destruct (decide k rules (Recorded ids) fact pr e) eqn:Ed; [exact I|].
      rewrite (more_writers_only_add_asks k rules ids ids' fact pr e Hi Ed).
      destruct rules as [rs|]; cbn [needs_person].
      + destruct (unread_account_asks k (Rules_read rs) (Recorded ids') fact pr e), j; exact I.
      + unfold unread_account_asks. rewrite andb_false_r. exact I.
  Qed.

  (** L18. More rows can only make the answerer stricter. *)
  Theorem more_rows_never_relax_the_answerer :
    forall j k rs rs' record fact pr e,
      incl rs rs' ->
      answerer_le (answered_by j k (Rules_read rs) record fact pr e)
                  (answered_by j k (Rules_read rs') record fact pr e).
  Proof.
    intros j k rs rs' record fact pr e Hi. unfold answered_by.
    destruct (unread_account_asks k (Rules_read rs) record fact pr e) eqn:Eu.
    - assert (unread_account_asks k (Rules_read rs') record fact pr e = true) as ->;
        [|destruct j; exact I].
      unfold unread_account_asks in *. apply andb_prop in Eu. destruct Eu as [Eo Eu].
      rewrite Eo. destruct record as [ids|]; [|discriminate Eu].
      apply andb_prop in Eu. destruct Eu as [Ea Er].
      rewrite Ea, (rule_asks_incl k rs rs' e Hi Er). reflexivity.
    - destruct (decide k (Rules_read rs) record fact pr e) eqn:Ed; [exact I|].
      rewrite (more_rows_only_add_asks k rs rs' record fact pr e Hi Ed).
      destruct record as [ids|]; cbn [needs_person].
      + destruct (unread_account_asks k (Rules_read rs') (Recorded ids) fact pr e), j; exact I.
      + unfold unread_account_asks. rewrite andb_false_r. exact I.
  Qed.

  (** ** The session record *)

  Definition session_step (record : list (identity P S)) (ev : session_event P S)
      : list (identity P S) :=
    match ev with
    | Entered ids => ids ++ record
    | Compacted => record
    | New_session => []
    end.

  Fixpoint session_run (record : list (identity P S)) (evs : list (session_event P S))
      : list (identity P S) :=
    match evs with
    | [] => record
    | ev :: rest => session_run (session_step record ev) rest
    end.

  (** L7. Until a new session starts, the record never loses a writer. *)
  Theorem record_only_grows :
    forall evs record, ~ In New_session evs -> incl record (session_run record evs).
  Proof.
    induction evs as [|ev rest IH]; intros record Hn; simpl.
    - apply incl_refl.
    - apply incl_tran with (session_step record ev).
      + destruct ev as [ids| |]; simpl.
        * apply incl_appr, incl_refl.
        * apply incl_refl.
        * exfalso. apply Hn. left. reflexivity.
      + apply IH. intro H. apply Hn. right. exact H.
  Qed.

  (** L7. Compaction does not touch the record. *)
  Theorem compaction_keeps_the_record :
    forall record, session_step record Compacted = record.
  Proof. reflexivity. Qed.

  Theorem entered_writers_are_recorded :
    forall record ids, incl ids (session_step record (Entered ids)).
  Proof. intros record ids. simpl. apply incl_appl, incl_refl. Qed.

  (** What a row written by this session carries. *)
  Definition carried (r : record_state P S) : list (identity P S) :=
    match r with
    | Recorded ids => ids
    | Unrecorded => [Unknown_writer]
    end.


  Theorem unrecorded_carries_unknown : carried Unrecorded = [Unknown_writer].
  Proof. reflexivity. Qed.

  (** L6. A conversation older than its record starts one from what it
      carries. Until more text enters, a row then asks exactly when it names
      [Unknown]: the operator's choice decides, not the record that was
      missing. *)
  Theorem midway_start_asks_where_unknown_is_named :
    forall k rs fact pr e,
      decide k (Rules_read rs)
        (Recorded (session_run [] [Entered (carried Unrecorded)])) fact pr e = Ask
      <->
      askable e = true /\
      exists r, In r rs /\ rule_keeper r = k /\
        In Unknown (rule_writers r) /\ In e (rule_ask r).
  Proof.
    intros k rs fact pr e.
    change (session_run [] [Entered (carried Unrecorded)])
      with [@Unknown_writer P S].
    assert (standings fact pr [Unknown_writer] = [Unknown]) as Es by reflexivity.
    split.
    - intro H. apply ask_has_a_reason in H. destruct H as [Ho H].
      split; [exact Ho|].
      destruct H as [[rs' [ids [r [Hrs [Hids [Hin Hm]]]]]]
                    | [[rs' [r [_ [Hids _]]]] | [Hrs _]]].
      + injection Hrs as Hrs. injection Hids as Hids. subst rs' ids.
        apply rules_for_In in Hin. destruct Hin as [Hin Hk].
        rewrite Es in Hm. unfold rule_matches in Hm.
        apply andb_prop in Hm. destruct Hm as [Hw He].
        apply existsb_exists in Hw. destruct Hw as [w [Hw Hmem]].
        apply mem_standing_In in Hmem. destruct Hmem as [Hu | []]. subst w.
        exists r. split; [exact Hin|]. split; [exact Hk|].
        split; [exact Hw | apply mem_effect_In; exact He].
      + discriminate Hids.
      + discriminate Hrs.
    - intros [Ho [r [Hr [Hk [Hw He]]]]].
      apply (rule_is_enforced k rs [Unknown_writer] fact pr e r Unknown Hr Hk Hw).
      + rewrite Es. left. reflexivity.
      + exact He.
      + exact Ho.
  Qed.

  (** ** Entry paths *)

  Definition tool_effect (t : tool_ref P S) : effect_kind :=
    match t with Known e _ => e | Unresolved => Writes_outside end.

  Definition tool_writers (t : tool_ref P S) : list (identity P S) :=
    match t with Known _ ws => ws | Unresolved => [Unknown_writer] end.

  (** The sandbox decides whether its effective network is closed.
      Every other command may have read another writer's text. A command can
      read a stored result as its input, and the store keeps no record of who
      wrote one. *)
  Definition command_writers (offline stored_stdin : bool) : list (identity P S) :=
    if offline then Workspace :: (if stored_stdin then [Unknown_writer] else [])
    else [Unknown_writer].

  Definition entry_writers (en : entry P S) : list (identity P S) :=
    match en with
    | Installed => []
    | Spoken i => [i]
    | Embedded ids => ids
    | Host_signal answered => answered
    | Carried_row (Some ids) => ids
    | Carried_row None => [Unknown_writer]
    | Tool_result t => tool_writers t
    | Native_runtime_start => [Unknown_writer]
    end.

  (** L8. A row without the field reads as unknown. *)
  Theorem unstamped_row_is_unknown : entry_writers (Carried_row None) = [Unknown_writer].
  Proof. reflexivity. Qed.

  Theorem native_runtime_starts_unknown : entry_writers Native_runtime_start = [Unknown_writer].
  Proof. reflexivity. Qed.

  (** L9. A receiving session keeps what the row carried until a new session
      starts; a session whose record was lost carries [Unknown_writer]. *)
  Theorem carried_writers_stay :
    forall evs record r,
      ~ In New_session evs ->
      incl (carried r)
        (session_run
           (session_step record (Entered (entry_writers (Carried_row (Some (carried r))))))
           evs).
  Proof.
    intros evs record r Hn.
    apply incl_tran with (session_step record (Entered (carried r))).
    - apply entered_writers_are_recorded.
    - apply record_only_grows. exact Hn.
  Qed.

  (** L14. A name outside every vocabulary writes outside and returns
      unknown text. *)
  Theorem unresolved_tool_writes_outside :
    tool_effect Unresolved = Writes_outside /\ tool_writers Unresolved = [Unknown_writer].
  Proof. split; reflexivity. Qed.

  (** A tool an Add-on exports. [operator_owned] says the operator's
      declaration installed the package, [named_read] that the package file
      names the tool in [read_tools]. What the worker says of the tool while it
      runs is no input. *)
  Definition addon_effect (operator_owned named_read : bool) : effect_kind :=
    if operator_owned && named_read then Within else Writes_outside.

  (** L14b. Only the file of a package the operator installed makes an exported
      tool a read. Every other exported tool writes outside. *)
  Theorem addon_tool_is_a_read_only_by_the_operators_file :
    forall operator_owned named_read,
      (addon_effect operator_owned named_read = Within
       <-> operator_owned = true /\ named_read = true) /\
      (addon_effect operator_owned named_read <> Within ->
       addon_effect operator_owned named_read = Writes_outside).
  Proof. intros [|] [|]; cbn; intuition congruence. Qed.

  (** L14c. A named read of an operator's Add-on runs whatever the rules and
      the record say, an unread patch folder and a lost record included. *)
  Theorem declared_addon_read_is_never_asked :
    forall k rules record fact pr,
      decide k rules record fact pr (addon_effect true true) = Run.
  Proof. intros k rules record fact pr. destruct rules; reflexivity. Qed.

  (** L15. Command output is the workspace's alone exactly when the command
      ran offline and read no stored result. *)
  Theorem command_output_is_the_workspace_only_offline :
    forall offline stored_stdin,
      (command_writers offline stored_stdin = [Workspace]
       <-> offline = true /\ stored_stdin = false) /\
      (offline <> true -> command_writers offline stored_stdin = [Unknown_writer]).
  Proof. intros [] []; simpl; intuition discriminate. Qed.

  (** L15. A stored result read as a command's input leaves what any row
      without a record leaves, wherever the command runs. *)
  Theorem a_piped_result_enters_as_an_unstamped_row :
    forall offline, incl (entry_writers (Carried_row None)) (command_writers offline true).
  Proof. intros [] i Hi; simpl in *; intuition. Qed.

  (** ** Writers the host can name *)

  (** L20. A writer the record names when the text enters is asked about until
      a new session starts. The laws below name that writer path by path. *)
  Theorem a_named_writer_is_asked_about :
    forall k rs r record ids later i w fact pr e,
      In i ids -> standing_of fact pr i = Some w ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered ids :: later))) fact pr e = Ask.
  Proof.
    intros k rs r record ids later i w fact pr e Hi Hs Hr Hk Hw He Ho Hn.
    apply (rule_is_enforced k rs _ fact pr e r w Hr Hk Hw); [|exact He|exact Ho].
    apply standings_In. exists i. split; [|exact Hs].
    cbn [session_run]. apply (record_only_grows later _ Hn).
    apply entered_writers_are_recorded. exact Hi.
  Qed.

  (** L20. A command that read a stored result is asked about by a row that
      names [Unknown], in an offline sandbox too. *)
  Theorem a_piped_result_is_asked_about :
    forall k rs r record later offline fact pr e,
      In r rs -> rule_keeper r = k ->
      In Unknown (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered (command_writers offline true) :: later)))
        fact pr e = Ask.
  Proof.
    intros k rs r record later offline fact pr e Hr Hk Hw He Ho Hn.
    apply (a_named_writer_is_asked_about k rs r record _ later Unknown_writer Unknown);
      try assumption; [|reflexivity].
    apply a_piped_result_enters_as_an_unstamped_row. left. reflexivity.
  Qed.

  (** [own]: the author is the account this Keeper posts with. [marked]:
      Discord marks the author as a bot. [webhook]: a webhook sent it. *)
  Definition poster_of (own marked webhook : bool) : poster :=
    if own then This_bot else if marked || webhook then App else Account.

  (** The writer of a Discord message. [None]: Discord names no author. *)
  Definition discord_writer (author : option (poster * S)) : identity P S :=
    match author with
    | Some (This_bot, a) => Bot_app a
    | Some (App, a) => Bot_app a
    | Some (Account, u) => Discord_account u
    | None => Unknown_writer
    end.

  (** L20. A message is an account's exactly when Discord names that author
      and marks it as no app's. *)
  Theorem a_discord_account_is_a_named_author :
    forall author u, discord_writer author = Discord_account u <-> author = Some (Account, u).
  Proof.
    intros [[[| |] a]|] u; simpl; split; intro H; try discriminate H;
      injection H as ->; reflexivity.
  Qed.

  Theorem a_discord_account_carries_no_mark :
    forall own marked webhook u,
      discord_writer (Some (poster_of own marked webhook, u)) = Discord_account u <->
      own = false /\ marked = false /\ webhook = false.
  Proof. intros [] [] [] u; simpl; split; intro H; intuition congruence. Qed.

  (** L20. A page read from Discord is asked about for every account on it.
      [ids] also holds what Discord shows without naming who wrote it. *)
  Theorem a_discord_page_is_asked_about :
    forall k rs r record page ids later u fact pr e,
      In (Some (Account, u)) page -> incl (map discord_writer page) ids ->
      In r rs -> rule_keeper r = k ->
      In Stranger (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered ids :: later))) fact pr e = Ask.
  Proof.
    intros k rs r record page ids later u fact pr e Hu Hi Hr Hk Hw He Ho Hn.
    apply (a_named_writer_is_asked_about k rs r record ids later (Discord_account u) Stranger);
      try assumption; [|reflexivity].
    apply Hi, in_map_iff. exists (Some (Account, u)). split; [reflexivity | exact Hu].
  Qed.

  (** L20. The rows that wake a turn enter together before it runs. A row
      that names a writer is asked about, whatever other rows came with it. *)
  Theorem a_waking_row_is_asked_about :
    forall k rs r record rows row later i w fact pr e,
      In row rows -> In i (entry_writers row) -> standing_of fact pr i = Some w ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered (flat_map entry_writers rows) :: later)))
        fact pr e = Ask.
  Proof.
    intros k rs r record rows row later i w fact pr e Hrow Hi Hs Hr Hk Hw He Ho Hn.
    apply (a_named_writer_is_asked_about k rs r record _ later i w); try assumption.
    apply in_flat_map. exists row. split; assumption.
  Qed.

  Theorem a_waking_discord_message_is_asked_about :
    forall k rs r record rows later u fact pr e,
      In (Embedded [Discord_account u]) rows ->
      In r rs -> rule_keeper r = k ->
      In Stranger (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered (flat_map entry_writers rows) :: later)))
        fact pr e = Ask.
  Proof.
    intros k rs r record rows later u fact pr e Hrow Hr Hk Hw He Ho Hn.
    apply (a_waking_row_is_asked_about k rs r record rows (Embedded [Discord_account u]) later
             (Discord_account u) Stranger);
      try assumption; [left; reflexivity | reflexivity].
  Qed.

  (** Whose words a session holds: the writers of the text that entered since
      it last started, and a writer nobody can name when its record cannot be
      read. *)
  Definition holds_words_of (state : record_state P S) (i : identity P S) : Prop :=
    match state with
    | Recorded held =>
        exists before ids later,
          held = session_run before (Entered ids :: later) /\
          In i ids /\ ~ In New_session later
    | Unrecorded => i = Unknown_writer
    end.

  (** The name a writer goes by at the Keeper a reply is handed to. A Keeper
      judges a Slack account by its own app and guests. The other Keeper can
      have no app, or one the same person registered through another account.
      So an account that is a person's by the facts of the Keeper it wrote to
      goes as that person, and every other writer as recorded. *)
  Definition handed_as (known : S -> S -> account_fact P) (i : identity P S) : identity P S :=
    match i with
    | Slack_account (Some t) u =>
        match known t u with
        | Linked q true => Masc_person q
        | Linked _ false | Admitted_guest | No_grant | Not_read => i
        end
    | Slack_account None _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
    | Web_domain _ | Addon_output _ _ | Workspace | Unknown_writer => i
    end.

  (** The writers a reply brings from the session that wrote it. [known] is
      what the answering Keeper's records say of an account. *)
  Definition handed_record (known : S -> S -> account_fact P) (r : record_state P S)
      : list (identity P S) :=
    map (handed_as known) (carried r).

  (** L20. No other writer is renamed: not an account the answering Keeper
      takes for a guest's or a stranger's, and not one it could not read. *)
  Theorem only_a_known_persons_account_is_renamed :
    forall known i,
      handed_as known i = i \/
      exists t u q,
        i = Slack_account (Some t) u /\ known t u = Linked q true /\
        handed_as known i = Masc_person q.
  Proof.
    intros known i. destruct i as [[t|] u|u|p| |a|d|pk o| |]; try (left; reflexivity).
    destruct (known t u) as [q usable| | |] eqn:E;
      [destruct usable | | |]; try (left; cbn [handed_as]; rewrite E; reflexivity).
    right. exists t, u, q. split; [reflexivity|]. split; [exact E|].
    cbn [handed_as]. rewrite E. reflexivity.
  Qed.

  (** L20. The words of a person's account are judged the same at every
      Keeper they are handed to, whatever its own app says of the account,
      and never as an account that could not be read. *)
  Theorem a_handed_person_is_judged_the_same_everywhere :
    forall known here there pr t u q,
      known t u = Linked q true ->
      standing_of here pr (handed_as known (Slack_account (Some t) u)) =
      standing_of there pr (handed_as known (Slack_account (Some t) u)) /\
      unread_account here pr (handed_as known (Slack_account (Some t) u)) = false.
  Proof.
    intros known here there pr t u q H. cbn [handed_as]. rewrite H.
    split; [reflexivity|]. unfold unread_account. apply andb_false_r.
  Qed.

  (** L20. Words that are nobody else's by the facts of the answering Keeper
      are nobody else's at the Keeper they are handed to. *)
  Theorem own_words_are_handed_on_as_own :
    forall known here pr i,
      standing_of known pr i = None -> standing_of here pr (handed_as known i) = None.
  Proof.
    intros known here pr i H.
    destruct i as [[t|] u|u|p| |a|d|pk o| |]; try exact H.
    cbv in H |- *. destruct (known t u) as [q [|]| | |]; try exact H;
      destruct pr; discriminate H.
  Qed.

  Lemma own_words_are_read :
    forall fact pr i, standing_of fact pr i = None -> unread_account fact pr i = false.
  Proof.
    intros fact pr i H.
    destruct i as [[t|] u|u|p| |a|d|pk o| |];
      try (unfold unread_account; apply andb_false_r); [|discriminate H].
    cbv in H |- *. destruct (fact t u) as [q [|]| | |], pr as [p| |];
      try discriminate H; try reflexivity; destruct (p_eqb p q); reflexivity.
  Qed.

  (** L20. A reply from a session that holds no other words asks nothing at
      the Keeper that gets it, whatever that Keeper's app and rows are. *)
  Theorem a_reply_with_own_words_only_asks_nothing :
    forall j k rules known here pr answering e,
      (forall i, In i (carried answering) -> standing_of known pr i = None) ->
      answered_by j k rules (Recorded (handed_record known answering)) here pr e = No_question.
  Proof.
    intros j k rules known here pr answering e H.
    assert (forall i, In i (handed_record known answering) -> standing_of here pr i = None) as Hs.
    { intros i Hi. apply in_map_iff in Hi. destruct Hi as [x [<- Hx]].
      apply own_words_are_handed_on_as_own, H, Hx. }
    apply no_question_iff_run. split.
    - apply own_text_runs.
      destruct (standings here pr (handed_record known answering)) as [|s l] eqn:E; [reflexivity|].
      exfalso.
      assert (In s (standings here pr (handed_record known answering))) as Hin
        by (rewrite E; left; reflexivity).
      apply standings_In in Hin. destruct Hin as [i [Hi Hsi]].
      rewrite (Hs i Hi) in Hsi. discriminate Hsi.
    - unfold unread_account_asks. destruct rules as [rs|]; [|apply andb_false_r].
      assert (existsb (unread_account here pr) (handed_record known answering) = false) as ->;
        [|apply andb_false_r].
      destruct (existsb (unread_account here pr) (handed_record known answering)) eqn:E;
        [|reflexivity].
      apply existsb_exists in E. destruct E as [i [Hi Hu]].
      rewrite (own_words_are_read here pr i (Hs i Hi)) in Hu. discriminate Hu.
  Qed.

  (** L20. A Keeper's answer comes back to the Keeper that asked for it with
      the record of the session that wrote it. The asking session then holds
      every writer whose words the answering one held, whatever other rows
      came with the answer. *)
  Theorem a_handed_reply_keeps_its_writers :
    forall known answering record rows later i,
      holds_words_of answering i ->
      In (Carried_row (Some (handed_record known answering))) rows ->
      ~ In New_session later ->
      In (handed_as known i) (session_run record (Entered (flat_map entry_writers rows) :: later)).
  Proof.
    intros known answering record rows later i Hi Hrow Hn.
    assert (In i (carried answering)) as Hc.
    { destruct answering as [held|]; cbn [holds_words_of carried] in *.
      - destruct Hi as [before [ids [after [-> [Hin Hs]]]]].
        cbn [session_run]. apply (record_only_grows after _ Hs).
        apply entered_writers_are_recorded. exact Hin.
      - left. symmetry. exact Hi. }
    cbn [session_run]. apply (record_only_grows later _ Hn).
    apply entered_writers_are_recorded.
    apply in_flat_map. exists (Carried_row (Some (handed_record known answering))).
    split; [exact Hrow | exact (in_map (handed_as known) _ i Hc)].
  Qed.

  Theorem a_handed_reply_is_asked_about :
    forall k rs r known answering record rows later i w fact pr e,
      holds_words_of answering i -> standing_of fact pr (handed_as known i) = Some w ->
      In (Carried_row (Some (handed_record known answering))) rows ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered (flat_map entry_writers rows) :: later)))
        fact pr e = Ask.
  Proof.
    intros k rs r known answering record rows later i w fact pr e Hi Hs Hrow Hr Hk Hw He Ho Hn.
    apply (rule_is_enforced k rs _ fact pr e r w Hr Hk Hw); [|exact He|exact Ho].
    apply standings_In. exists (handed_as known i). split; [|exact Hs].
    apply (a_handed_reply_keeps_its_writers known answering); assumption.
  Qed.

  (** Text an Add-on handed over, with the (installation, output) pairs it
      came from. A pair says which Add-on, not who wrote the text it relays,
      so that writer stays unknown until the package declares one. *)
  Definition addon_writers (outputs : list (S * S)) : list (identity P S) :=
    Unknown_writer :: map (fun o => Addon_output (fst o) (snd o)) outputs.

  (** L20. Such text is asked about by a row that names [Addon_outside] as
      soon as one output is known, and by one that names [Unknown] always.
      [ids] also holds what entered beside it. *)
  Theorem an_addon_text_is_asked_about :
    forall k rs r record ids outputs later w fact pr e,
      incl (addon_writers outputs) ids ->
      w = Unknown \/ (w = Addon_outside /\ outputs <> []) ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In e (rule_ask r) -> askable e = true ->
      ~ In New_session later ->
      decide k (Rules_read rs)
        (Recorded (session_run record (Entered ids :: later))) fact pr e = Ask.
  Proof.
    intros k rs r record ids outputs later w fact pr e Hi Hs Hr Hk Hw He Ho Hn.
    destruct Hs as [-> | [-> Hne]].
    - apply (a_named_writer_is_asked_about k rs r record ids later Unknown_writer Unknown);
        try assumption; [|reflexivity].
      apply Hi. left. reflexivity.
    - destruct outputs as [|[a out] rest]; [contradiction Hne; reflexivity|].
      apply (a_named_writer_is_asked_about k rs r record ids later (Addon_output a out)
               Addon_outside);
        try assumption; [|reflexivity].
      apply Hi. right. left. reflexivity.
  Qed.

  (** ** Principal *)

  Definition principal_of (sp : speaker P) : principal P :=
    match sp with
    | Dashboard (Some p) _ => Person p
    | Dashboard None true => Operator
    | Dashboard None false => Nobody
    | Linked_channel_person p => Person p
    | Unverified_channel_person => Nobody
    | Agent_session => Nobody
    | Keeper_sender c => c
    | Autonomous_wake (Some p) => Person p
    | Autonomous_wake None => Nobody
    | Schedule_tick c => c
    | Resumed c => c
    end.

  (** Who opened the turn. [owner] is the person whose own turn this is: the
      owner of a person's Keeper, whom the host compared with the caller. A
      guest's turn of that Keeper has none, nor has an operator's Keeper.
      Another Keeper's message carries no principal yet. *)
  Definition speaker_of (owner : option P) (i : input_speaker P) : speaker P :=
    match i with
    | Owner_spoke verified accountless =>
        match owner with
        | Some o => Dashboard (Some o) false
        | None => Dashboard verified accountless
        end
    | Account_spoke allowed =>
        match owner, allowed with
        | Some o, _ => Linked_channel_person o
        | None, Some p => Linked_channel_person p
        | None, None => Unverified_channel_person
        end
    | Guest_spoke => Unverified_channel_person
    | Keeper_spoke => Keeper_sender Nobody
    | Session_spoke => Agent_session
    | Host_woke => Autonomous_wake owner
    | Host_resumed =>
        Resumed match owner with Some o => Person o | None => Nobody end
    end.

  (** L11. A guest is nobody a turn may act for, whosever turn it is. *)
  Theorem a_guest_is_nobody_to_act_for :
    forall owner, principal_of (speaker_of owner Guest_spoke) = Nobody.
  Proof. reflexivity. Qed.

  (** L11. The owner's own turn acts for nobody else. *)
  Theorem an_owners_turn_acts_for_nobody_else :
    forall o i q, principal_of (speaker_of (Some o) i) = Person q -> q = o.
  Proof.
    intros o i q. destruct i; cbn; intro H; congruence.
  Qed.

  (** L11. Without an owner, a turn acts for a person only when the dashboard
      route verified them or the link log allows them for the account that
      wrote. *)
  Theorem without_an_owner_a_turn_acts_for_a_verified_person :
    forall i q, principal_of (speaker_of None i) = Person q ->
      (exists accountless, i = Owner_spoke (Some q) accountless) \/
      i = Account_spoke (Some q).
  Proof.
    intros i q. destruct i as [[p|] [|]|[p|]| | | | |]; cbn; intro H;
      try discriminate H; injection H as ->;
      solve [ right; reflexivity | left; eexists; reflexivity ].
  Qed.

  (** L11. The operator speaks only at the dashboard of an installation
      without accounts. *)
  Theorem the_operator_speaks_only_without_accounts :
    forall owner i, principal_of (speaker_of owner i) = Operator <->
      owner = None /\ i = Owner_spoke None true.
  Proof.
    intros owner i. split.
    - destruct owner as [o|], i as [[p|] [|]|[p|]| | | | |]; cbn; intro H;
        try discriminate H; split; reflexivity.
    - intros [-> ->]. reflexivity.
  Qed.

  (** L11. A speaker nobody verified has no principal. *)
  Theorem unverified_speakers_have_no_principal :
    principal_of Unverified_channel_person = Nobody /\ principal_of Agent_session = Nobody.
  Proof. split; reflexivity. Qed.

  (** L9. A carried principal is the principal of the receiving turn. *)
  Theorem carried_principal_is_kept :
    forall c, principal_of (Keeper_sender c) = c /\ principal_of (Schedule_tick c) = c /\
              principal_of (Resumed c) = c.
  Proof. intro c. split; [reflexivity | split; reflexivity]. Qed.

  (** L11. [Nobody] owns no text. *)
  Theorem nobody_owns_no_text : forall fact i, same_as fact Nobody i = false.
  Proof. intros fact i. destruct i as [[t|] u|u|p| |a|d|pk o| |]; reflexivity. Qed.

  (** L11. A turn nobody opened still tells its managers from everyone else. *)
  Theorem nobody_sees_every_writer_but_the_managers :
    forall fact i, standing_of fact Nobody i = None <-> operator_identity mgr fact i = true.
  Proof.
    intros fact i. unfold standing_of, own_words. rewrite nobody_owns_no_text. simpl.
    destruct (operator_identity mgr fact i); split; intro H; congruence.
  Qed.

  (** L19. A manager's words have no standing, whoever opened the turn. *)
  Theorem a_managers_words_have_no_standing :
    forall fact pr i, operator_identity mgr fact i = true -> standing_of fact pr i = None.
  Proof.
    intros fact pr i H. unfold standing_of, own_words. rewrite H, orb_true_r. reflexivity.
  Qed.

  (** L19. Only the principal's and the managers' words go without one. *)
  Theorem no_standing_means_own_words :
    forall fact pr i,
      standing_of fact pr i = None <->
      same_as fact pr i = true \/ operator_identity mgr fact i = true.
  Proof.
    intros fact pr i. unfold standing_of, own_words. rewrite <- orb_true_iff.
    destruct (same_as fact pr i || operator_identity mgr fact i);
      split; intro H; congruence.
  Qed.

  (** The writers a question is about: those whose words can ask. *)
  Definition asking_writers (fact : S -> S -> account_fact P) (pr : principal P)
      (ids : list (identity P S)) : list (identity P S) :=
    filter (fun i => negb (own_words fact pr i)) ids.

  Theorem asking_writers_have_a_standing :
    forall fact pr ids i,
      In i (asking_writers fact pr ids) <->
      In i ids /\ exists s, standing_of fact pr i = Some s.
  Proof.
    intros fact pr ids i. unfold asking_writers, standing_of. rewrite filter_In.
    destruct (own_words fact pr i); simpl; split; intros [Hi H]; split; try exact Hi.
    - discriminate H.
    - destruct H as [s H]. discriminate H.
    - eexists. reflexivity.
    - reflexivity.
  Qed.

  Lemma standings_of_asking_writers : forall fact pr ids,
      standings fact pr (asking_writers fact pr ids) = standings fact pr ids.
  Proof.
    intros fact pr ids. induction ids as [|i rest IH]; [reflexivity|].
    unfold asking_writers in *. cbn [filter].
    destruct (own_words fact pr i) eqn:E; cbn [negb standings].
    - assert (standing_of fact pr i = None) as -> by (unfold standing_of; rewrite E; reflexivity).
      exact IH.
    - rewrite IH. reflexivity.
  Qed.

  Lemma own_words_were_read : forall fact pr i,
      own_words fact pr i = true -> unread_account fact pr i = false.
  Proof.
    intros fact pr i H. unfold own_words in H. unfold unread_account.
    destruct (same_as fact pr i); [reflexivity|]. simpl in H.
    destruct i as [[t|] u| | | | | | | |]; try reflexivity; simpl in *.
    - destruct (fact t u); first [reflexivity | discriminate H].
    - discriminate H.
  Qed.

  Lemma unread_among_asking_writers : forall fact pr ids,
      existsb (unread_account fact pr) (asking_writers fact pr ids) =
      existsb (unread_account fact pr) ids.
  Proof.
    intros fact pr ids. induction ids as [|i rest IH]; [reflexivity|].
    unfold asking_writers in *. cbn [filter existsb].
    destruct (own_words fact pr i) eqn:E; cbn [negb].
    - rewrite (own_words_were_read fact pr i E). exact IH.
    - cbn [existsb]. rewrite IH. reflexivity.
  Qed.

  (** L19. Whether a call asks, and who answers, is settled by the writers
      whose words can ask. *)
  Theorem asking_writers_settle_the_question :
    forall k rules ids fact pr e,
      decide k rules (Recorded (asking_writers fact pr ids)) fact pr e =
        decide k rules (Recorded ids) fact pr e /\
      forall judge_on,
        answered_by judge_on k rules (Recorded (asking_writers fact pr ids)) fact pr e =
        answered_by judge_on k rules (Recorded ids) fact pr e.
  Proof.
    intros k rules ids fact pr e.
    assert (decide k rules (Recorded (asking_writers fact pr ids)) fact pr e =
            decide k rules (Recorded ids) fact pr e) as Hd
      by (unfold decide; rewrite standings_of_asking_writers; reflexivity).
    split; [exact Hd|]. intro judge_on.
    unfold answered_by. rewrite Hd. unfold unread_account_asks, needs_person.
    rewrite unread_among_asking_writers. reflexivity.
  Qed.

  (** L19. A manager's words in the record change neither: they ask nothing
      by themselves and hide nobody else's. *)
  Theorem a_managers_words_change_no_decision :
    forall k rules ids i fact pr e,
      operator_identity mgr fact i = true ->
      decide k rules (Recorded (i :: ids)) fact pr e =
        decide k rules (Recorded ids) fact pr e /\
      forall judge_on,
        answered_by judge_on k rules (Recorded (i :: ids)) fact pr e =
        answered_by judge_on k rules (Recorded ids) fact pr e.
  Proof.
    intros k rules ids i fact pr e H.
    assert (asking_writers fact pr (i :: ids) = asking_writers fact pr ids) as Ha
      by (unfold asking_writers; cbn [filter]; unfold own_words at 1;
          rewrite H, orb_true_r; reflexivity).
    destruct (asking_writers_settle_the_question k rules (i :: ids) fact pr e) as [D1 A1].
    destruct (asking_writers_settle_the_question k rules ids fact pr e) as [D2 A2].
    rewrite Ha in D1, A1. split; [congruence|].
    intro judge_on. rewrite <- A1. apply A2.
  Qed.

  (** L10. Standing is relative to the principal. *)
  Theorem own_person_has_no_standing :
    forall fact p, standing_of fact (Person p) (Masc_person p) = None.
  Proof.
    intros fact p. unfold standing_of, own_words, same_as. rewrite p_eqb_refl. reflexivity.
  Qed.

  Theorem another_person_is_linked :
    forall fact p q, p <> q -> person_manages mgr p = false ->
      standing_of fact (Person q) (Masc_person p) = Some Linked_person.
  Proof.
    intros fact p q H Hm. unfold standing_of, own_words, same_as, operator_identity. rewrite Hm.
    destruct (p_eqb q p) eqn:E; [|reflexivity].
    apply p_eqb_eq in E. subst. exfalso. apply H. reflexivity.
  Qed.

  (** ** Approval *)

  Definition grant_applies (fact : S -> S -> account_fact P) (g : grant P S)
      (now : record_state P S) (pr : principal P) : bool :=
    match now with
    | Recorded ids =>
        principal_eqb (granted_principal g) pr &&
        forallb (mem_identity (granted_record g)) (asking_writers fact pr ids)
    | Unrecorded => false
    end.

  (** L12. An approval holds only for its principal, and only while every
      writer whose words can ask is one it saw. The accounts are read again
      each time, so a writer who loses the authority over the Keeper counts
      from then on. *)
  Theorem grant_holds_only_for_what_it_saw :
    forall fact g now pr,
      grant_applies fact g now pr = true ->
      granted_principal g = pr /\
      exists ids, now = Recorded ids /\
        forall i s, In i ids -> standing_of fact pr i = Some s -> In i (granted_record g).
  Proof.
    intros fact g now pr H. unfold grant_applies in H.
    destruct now as [ids|]; [|discriminate H].
    apply andb_prop in H. destruct H as [Hp Hall].
    split; [apply principal_eqb_eq; exact Hp|].
    exists ids. split; [reflexivity|].
    intros i s Hi Hs. rewrite forallb_forall in Hall. apply mem_identity_In. apply Hall.
    apply asking_writers_have_a_standing. split; [exact Hi | exists s; exact Hs].
  Qed.

  (** L12. While the record cannot be read, no approval applies. *)
  Theorem no_grant_without_a_record :
    forall fact g pr, grant_applies fact g Unrecorded pr = false.
  Proof. reflexivity. Qed.

  (** An approval made for the writers whose words asked holds for the
      session it was asked in. *)
  Theorem grant_holds_for_the_session_it_saw :
    forall fact ids pr,
      grant_applies fact (mk_grant (asking_writers fact pr ids) pr) (Recorded ids) pr = true.
  Proof.
    intros fact ids pr. unfold grant_applies. simpl. rewrite principal_eqb_refl. simpl.
    apply forallb_forall. intros i Hi. apply mem_identity_In. exact Hi.
  Qed.

  (** L20. An approval is compared as a resume of the turn that asked, so it
      holds there whoever opened that turn. *)
  Theorem a_resumed_question_takes_its_grant :
    forall fact ids sp,
      let asked := principal_of sp in
      grant_applies fact (mk_grant (asking_writers fact asked ids) asked) (Recorded ids)
        (principal_of (Resumed asked)) = true.
  Proof. intros fact ids sp asked. exact (grant_holds_for_the_session_it_saw fact ids asked). Qed.

  (** L20. Comparing it for the principal of the wake itself refuses every
      approval a person's turn asked for: an Operator Keeper's wake works for
      nobody. *)
  Theorem an_autonomous_wake_takes_no_persons_grant :
    forall fact g now p, granted_principal g = Person p ->
      grant_applies fact g now (principal_of (Autonomous_wake None)) = false.
  Proof. intros fact g now p H. unfold grant_applies. rewrite H. destruct now; reflexivity. Qed.

  (** L19. A manager who speaks after the question was put leaves the
      approval as it was. *)
  Theorem a_managers_later_words_keep_the_grant :
    forall fact g ids i pr,
      operator_identity mgr fact i = true ->
      grant_applies fact g (Recorded (i :: ids)) pr = grant_applies fact g (Recorded ids) pr.
  Proof.
    intros fact g ids i pr H. unfold grant_applies, asking_writers. cbn [filter].
    unfold own_words at 1. rewrite H, orb_true_r. reflexivity.
  Qed.

  (** ** Who may answer *)

  (** The answerer may order this Keeper. The same judgment leaves their words
      without a standing, so what they wrote in the session is no reason to
      refuse them. The console names no account to check. While the record
      cannot be read the question cannot say whose words it is about, and
      nobody answers it. *)
  Definition answer_accepted (fact : S -> S -> account_fact P) (record : record_state P S)
      (a : identity P S) : bool :=
    match record with
    | Unrecorded => false
    | Recorded _ =>
        match a with
        | Operator_console => false
        | Slack_account _ _ | Discord_account _ | Masc_person _ | Bot_app _ | Web_domain _
        | Addon_output _ _ | Workspace | Unknown_writer => operator_identity mgr fact a
        end
    end.

  (** L13. *)
  Theorem only_a_manager_answers :
    forall fact record a,
      answer_accepted fact record a = true ->
      operator_identity mgr fact a = true /\ exists ids, record = Recorded ids.
  Proof.
    intros fact [ids|] a H; [|discriminate H]. split; [|exists ids; reflexivity].
    destruct a; first [exact H | discriminate H].
  Qed.

  (** L13. An account whose words can ask cannot answer, whoever opened the
      turn. *)
  Theorem an_account_whose_words_ask_cannot_answer :
    forall fact record pr a s,
      standing_of fact pr a = Some s -> answer_accepted fact record a = false.
  Proof.
    intros fact record pr a s Hs.
    destruct (answer_accepted fact record a) eqn:Ha; [|reflexivity].
    apply only_a_manager_answers in Ha. destruct Ha as [Ho _].
    rewrite (a_managers_words_have_no_standing fact pr a Ho) in Hs. discriminate Hs.
  Qed.

  (** L13. A person who may order the Keeper answers, whatever the session
      holds, their own words included. *)
  Theorem a_manager_answers_beside_their_own_words :
    forall fact ids p, person_manages mgr p = true -> answer_accepted fact (Recorded ids) (Masc_person p) = true.
  Proof. intros fact ids p H. exact H. Qed.

  (** L13. *)
  Theorem nobody_answers_without_a_record :
    forall fact a, answer_accepted fact Unrecorded a = false.
  Proof. reflexivity. Qed.

  (** ** Saving a row *)

  Definition save_check (registered : bool) (p : posture) (r : rule K) : save_result :=
    if negb registered then Refused Unregistered_keeper
    else
      match p with
      | Native_full => Refused Native_full_keeper
      | No_client | Native_none | Native_read =>
          match rule_writers r with
          | [] => Refused No_writers
          | _ :: _ =>
              match rule_ask r with
              | [] => Refused No_asks
              | _ :: _ => if forallb askable (rule_ask r) then Saved else Refused Asks_inward
              end
          end
      end.

  (** A registered Keeper can receive its policy before a client is selected.
      The client must honor the saved rows when it is launched. *)
  Theorem a_parked_keeper_keeps_its_rule :
    forall r : rule K, save_check true No_client r = save_check true Native_none r.
  Proof. reflexivity. Qed.

  (** L16. A saved row names a registered Keeper the host can see act, some
      writers, and only effects another person can notice. *)
  Theorem a_saved_row_is_enforceable :
    forall registered p r,
      save_check registered p r = Saved ->
      registered = true /\ p <> Native_full /\ rule_writers r <> [] /\
      rule_ask r <> [] /\ (forall e, In e (rule_ask r) -> askable e = true).
  Proof.
    intros registered p [keeper ws es] H. unfold save_check in H. simpl in *.
    destruct registered; simpl in H; [|discriminate H].
    destruct p; [ | | | discriminate H];
      (destruct ws as [|w ws]; [discriminate H|];
       destruct es as [|e es]; [discriminate H|];
       destruct (forallb askable (e :: es)) eqn:Ef; [|discriminate H];
       split; [reflexivity|]; split; [discriminate|]; split; [discriminate|];
       split; [discriminate|];
       intros x Hx; rewrite forallb_forall in Ef; apply Ef; exact Hx).
  Qed.

  Theorem a_saved_row_is_enforced :
    forall registered p k rs ids fact pr e r w,
      save_check registered p r = Saved ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In w (standings fact pr ids) -> In e (rule_ask r) ->
      decide k (Rules_read rs) (Recorded ids) fact pr e = Ask.
  Proof.
    intros registered p k rs ids fact pr e r w Hs Hr Hk Hw Hst He.
    destruct (a_saved_row_is_enforceable registered p r Hs) as [_ [_ [_ [_ Hout]]]].
    apply (rule_is_enforced k rs ids fact pr e r w); auto.
  Qed.
  (** ** Reading the rows *)

  Definition row_shape_ok (r : rule K) : bool :=
    match rule_writers r with
    | [] => false
    | _ :: _ =>
        match rule_ask r with
        | [] => false
        | _ :: _ => forallb askable (rule_ask r)
        end
    end.

  (** Every patch file's table counts, quarantined patch or not. A table that
      could not be read, or a row of the wrong shape, makes every row unread. *)
  Fixpoint read_tables (files : list (table_read K)) : rules_state K :=
    match files with
    | [] => Rules_read []
    | Table_unreadable :: _ => Rules_unread
    | Table_disabled :: rest => read_tables rest
    | Table_rows rows :: rest =>
        if forallb row_shape_ok rows then
          match read_tables rest with
          | Rules_read rs => Rules_read (rows ++ rs)
          | Rules_unread => Rules_unread
          end
        else Rules_unread
    end.

  Definition read_rules (f : folder_read K) : rules_state K :=
    match f with
    | Folder_files files => read_tables files
    | Folder_unreadable => Rules_unread
    end.

  (** L17. A folder that could not be listed makes every row unread. *)
  Theorem an_unlisted_folder_makes_rows_unread : read_rules Folder_unreadable = Rules_unread.
  Proof. reflexivity. Qed.

  (** A disabled patch adds no row; turning a patch off is a way to loosen. *)
  Theorem a_disabled_patch_adds_no_row :
    forall files, read_tables (Table_disabled :: files) = read_tables files.
  Proof. reflexivity. Qed.

  (** L17. Reading drops no row of any file. *)
  Theorem read_rows_keep_every_row :
    forall files rs, read_tables files = Rules_read rs ->
      forall rows r, In (Table_rows rows) files -> In r rows -> In r rs.
  Proof.
    induction files as [|f rest IH]; intros rs H rows r Hf Hr; simpl in *.
    - contradiction.
    - destruct f as [rows'| |]; [| |discriminate H].
      + destruct (forallb row_shape_ok rows'); [|discriminate H].
        destruct (read_tables rest) as [rs'|] eqn:E; [|discriminate H].
        injection H as H. subst rs. apply in_or_app.
        destruct Hf as [Hf | Hf].
        * injection Hf as Hf. subst rows'. left. exact Hr.
        * right. eapply IH; [reflexivity | exact Hf | exact Hr].
      + destruct Hf as [Hf | Hf]; [discriminate Hf|].
        eapply IH; [exact H | exact Hf | exact Hr].
  Qed.

  Theorem read_rows_are_well_shaped :
    forall files rs, read_tables files = Rules_read rs -> forall r, In r rs -> row_shape_ok r = true.
  Proof.
    induction files as [|f rest IH]; intros rs H r Hr; simpl in H.
    - injection H as H. subst rs. contradiction.
    - destruct f as [rows| |]; [| |discriminate H].
      + destruct (forallb row_shape_ok rows) eqn:Ok; [|discriminate H].
        destruct (read_tables rest) as [rs'|] eqn:E; [|discriminate H].
        injection H as H. subst rs. apply in_app_or in Hr. destruct Hr as [Hr | Hr].
        * rewrite forallb_forall in Ok. apply Ok. exact Hr.
        * eapply IH; [reflexivity | exact Hr].
      + eapply IH; [exact H | exact Hr].
  Qed.

  (** L17. One table that could not be read makes every row unread. *)
  Theorem an_unreadable_table_makes_rows_unread :
    forall files, In Table_unreadable files -> read_tables files = Rules_unread.
  Proof.
    induction files as [|f rest IH]; intro H; simpl.
    - contradiction.
    - destruct H as [H | H].
      + subst f. reflexivity.
      + destruct f as [rows| |]; [| exact (IH H) | reflexivity].
        destruct (forallb row_shape_ok rows); [|reflexivity].
        rewrite (IH H). reflexivity.
  Qed.

  (** L1 for read rows: a row the reader kept is enforced. *)
  Theorem a_read_row_is_enforced :
    forall f rs k ids fact pr e r w,
      read_rules f = Rules_read rs ->
      In r rs -> rule_keeper r = k ->
      In w (rule_writers r) -> In w (standings fact pr ids) -> In e (rule_ask r) ->
      decide k (Rules_read rs) (Recorded ids) fact pr e = Ask.
  Proof.
    intros f rs k ids fact pr e r w Hread Hr Hk Hw Hs He.
    apply (rule_is_enforced k rs ids fact pr e r w Hr Hk Hw Hs He).
    assert (row_shape_ok r = true) as Ok.
    { destruct f as [files|]; [|discriminate Hread].
      exact (read_rows_are_well_shaped files rs Hread r Hr). }
    unfold row_shape_ok in Ok. revert Ok.
    destruct (rule_writers r); [discriminate|].
    destruct (rule_ask r) as [|e0 es] eqn:Ea; [discriminate|].
    intro Ok. rewrite forallb_forall in Ok. apply Ok.
    first [exact He | (rewrite <- Ea; exact He)].
  Qed.
End Model.

(** ** Where an ask goes *)

Definition route_of (chat_gate : bool) (v : verdict) : route :=
  match v with
  | Run => Proceed
  | Ask => if chat_gate then Chat_ask else Gate_park
  end.

(** L13. An ask never proceeds; without a chat approval it waits in the
    Keeper Gate queue. *)
Theorem an_ask_never_proceeds : forall chat_gate, route_of chat_gate Ask <> Proceed.
Proof. intros [|]; discriminate. Qed.

Theorem an_ask_without_chat_goes_to_the_gate : route_of false Ask = Gate_park.
Proof. reflexivity. Qed.

(** ** Answering a live question

    A reviewer check can suspend or observe a change of authority. Only
    the host can prove that the physical waiter following that check is
    still the one it saw. A missing waiter can refer to the late-answer
    journal. A refused or still unverified reviewer cannot claim either
    the live prompt or an entry in that journal. *)

Inductive verification : Type := Slack_verification | Authority_snapshot.
Inductive reviewer_status : Type :=
| Authorized
| Unauthorized
| Verification_pending (why : verification)
| Obsolete.

Inductive claim_purpose : Type :=
| Answer_waiter
| Retire_waiter.

Inductive review_plan : Type :=
| Decline_reviewer
| Defer_review
| Consult_timeout
| Try_claim (purpose : claim_purpose).

Definition plan_review (checked : option reviewer_status) : review_plan :=
  match checked with
  | Some Unauthorized => Decline_reviewer
  | Some (Verification_pending _) => Defer_review
  | Some Authorized => Try_claim Answer_waiter
  | Some Obsolete => Try_claim Retire_waiter
  | None => Consult_timeout
  end.

(** An approval id can be reused by the upstream provider. The host must
    compare the captured waiter by physical identity under the lock. A
    timeout lookup never takes a newly arrived waiter. *)
Definition may_take_waiter (plan : review_plan) (same_waiter : bool) : bool :=
  match plan with
  | Try_claim _ => same_waiter
  | Decline_reviewer | Defer_review | Consult_timeout => false
  end.

Theorem only_reviewed_live_waiters_can_claim : forall status same,
  may_take_waiter (plan_review status) same = true <->
  same = true /\ (status = Some Authorized \/ status = Some Obsolete).
Proof. intros [[| |why|]|] []; simpl; intuition congruence. Qed.

Theorem only_authorized_can_answer : forall status,
  plan_review status = Try_claim Answer_waiter <-> status = Some Authorized.
Proof. intros [[| |why|]|]; simpl; split; congruence. Qed.

Theorem retire_only_obsolete : forall status,
  plan_review status = Try_claim Retire_waiter <-> status = Some Obsolete.
Proof. intros [[| |why|]|]; simpl; split; congruence. Qed.

Theorem no_waiter_before_timeout_lookup : forall status,
  plan_review status = Consult_timeout <-> status = None.
Proof. intros [[| |why|]|]; simpl; split; congruence. Qed.

Theorem a_replacement_waiter_is_never_taken : forall plan,
  may_take_waiter plan false = false.
Proof. intros []; reflexivity. Qed.

Theorem a_late_answer_cannot_take_a_waiter : forall same_waiter,
  may_take_waiter Consult_timeout same_waiter = false.
Proof. reflexivity. Qed.

(** The sequence ends when either the caller can try its first live claim or
    there is no answer. A caller can retry after any number of transient
    failures. The host rechecks authority each time. *)
Fixpoint first_claim (checks : list (option reviewer_status)) : option claim_purpose :=
  match checks with
  | [] => None
  | checked :: rest =>
    match plan_review checked with
    | Try_claim purpose => Some purpose
    | Decline_reviewer | Defer_review | Consult_timeout => first_claim rest
    end
  end.

Theorem verification_preserves_the_question :
  forall (prefix : list (option reviewer_status)) next,
    Forall (fun s => s = Some Unauthorized \/
                     exists why, s = Some (Verification_pending why)) prefix ->
    first_claim (prefix ++ next) = first_claim next.
Proof.
  intros prefix next H. induction H as [|s prefix case_ more IH].
  - reflexivity.
  - destruct case_ as [-> | [why ->]]; simpl; exact IH.
Qed.

(** * Bugs the laws refute

    Each theorem shows a plausible wrong implementation reaching the state a
    law forbids. Persons, outside ids and Keepers are [nat]. *)

Definition me : principal nat := Person 0.
Definition no_grant : nat -> nat -> account_fact nat := fun _ _ => No_grant.
Definition stranger_session : list (identity nat nat) := [Slack_account (Some 1) 2].
Definition guard : rule nat :=
  mk_rule 0 [Linked_person; Guest; Stranger; Bot; Web; Addon_outside; Unknown]
    [Posts_elsewhere; Hands_off; Persists; Writes_outside; Sends_to_network; Runs_code].
Definition other_keepers_row : rule nat := mk_rule 1 [Stranger] [Hands_off].

Definition no_manager : managers nat := mk_managers (fun _ => false) false.
Definition managed_by (p : nat) : managers nat := mk_managers (Nat.eqb p) false.
Definition nat_decide := @decide nat nat nat Nat.eqb Nat.eqb no_manager.

(** B1. The record is refolded from the messages that survived compaction. *)
Definition session_step_refold (record : list (identity nat nat))
    (ev : session_event nat nat) : list (identity nat nat) :=
  match ev with
  | Entered ids => ids ++ record
  | Compacted => []
  | New_session => []
  end.
Theorem bug_refold_after_compaction :
  nat_decide 0 (Rules_read [guard]) (Recorded (session_step stranger_session Compacted))
    no_grant me Hands_off = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded (session_step_refold stranger_session Compacted))
    no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B2. A delegation carries no record. *)
Theorem bug_delegation_carries_nothing :
  nat_decide 0 (Rules_read [guard])
    (Recorded (session_step [] (Entered (carried (Recorded stranger_session)))))
    no_grant me Writes_outside = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded (session_step [] (Entered [])))
    no_grant me Writes_outside = Run.
Proof. split; reflexivity. Qed.

(** B3. Standing is stored at read time: a colleague's text read in their
    own turn stays theirs in the next person's turn. *)
Definition decide_with_stored_standing (stored : list standing) (k : nat)
    (rs : list (rule nat)) (e : effect_kind) : verdict :=
  if askable e then
    if existsb (rule_matches stored e) (rules_for Nat.eqb k rs) then Ask else Run
  else Run.
Theorem bug_standing_stored_in_the_record :
  nat_decide 0 (Rules_read [guard]) (Recorded [Masc_person 1]) no_grant (Person 2) Hands_off = Ask /\
  decide_with_stored_standing (standings Nat.eqb no_manager no_grant (Person 1) [Masc_person 1])
    0 [guard] Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B3b. Words are told apart only by who opened the turn. A scheduled turn
    has nobody, so the manager's own words ask as a colleague's would. *)
Theorem bug_a_managers_words_as_anothers :
  let decide_for := @decide nat nat nat Nat.eqb Nat.eqb (managed_by 0) in
  decide_for 0 (Rules_read [guard]) (Recorded [Masc_person 0]) no_grant Nobody
    Posts_elsewhere = Run /\
  decide_for 0 (Rules_read [guard]) (Recorded [Masc_person 0; Masc_person 1]) no_grant Nobody
    Posts_elsewhere = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded [Masc_person 0]) no_grant Nobody
    Posts_elsewhere = Ask.
Proof. repeat split; reflexivity. Qed.

(** B4. A row without the field is read as an empty record. *)
Theorem bug_unstamped_row_is_empty :
  nat_decide 0 (Rules_read [guard]) (Recorded (entry_writers (Carried_row None)))
    no_grant me Hands_off = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded []) no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B5. The decision goes on after the record failed to save. *)
Theorem bug_unsaved_record_as_empty :
  nat_decide 0 (Rules_read [guard]) Unrecorded no_grant me Hands_off = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded []) no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B6. A patch file that does not parse, or a folder that could not be
    listed, is treated as no patch. *)
Definition readable (f : table_read nat) : bool :=
  match f with Table_rows _ | Table_disabled => true | Table_unreadable => false end.
Theorem bug_unreadable_patch_as_none :
  nat_decide 0 (read_rules (Folder_files [Table_unreadable])) (Recorded stranger_session)
    no_grant me Hands_off = Ask /\
  nat_decide 0 (read_rules (Folder_files (filter readable [Table_unreadable])))
    (Recorded stranger_session) no_grant me Hands_off = Run /\
  nat_decide 0 (read_rules Folder_unreadable) (Recorded stranger_session)
    no_grant me Hands_off = Ask /\
  nat_decide 0 (read_rules (Folder_files [])) (Recorded stranger_session)
    no_grant me Hands_off = Run.
Proof. repeat split; reflexivity. Qed.

(** B7. A quarantined patch drops its rows, or only the last patch counts.
    The reader of the rows gets each file's table whatever the patch check
    said; the wrong reader keeps only the tables of accepted patches. *)
Inductive patch_check : Type := Accepted | Quarantined.
Definition checked_files : list (patch_check * table_read nat) :=
  [(Quarantined, Table_rows [guard]); (Accepted, Table_rows [other_keepers_row])].
Definition accepted_only (fs : list (patch_check * table_read nat)) : list (table_read nat) :=
  map snd (filter (fun f => match fst f with Accepted => true | Quarantined => false end) fs).
Definition last_only (files : list (table_read nat)) : list (table_read nat) :=
  match rev files with f :: _ => [f] | [] => [] end.
Definition guard_files : list (table_read nat) :=
  [Table_rows [guard]; Table_rows [other_keepers_row]].
Theorem bug_rows_of_one_patch_only :
  nat_decide 0 (read_rules (Folder_files (map snd checked_files))) (Recorded stranger_session)
    no_grant me Hands_off = Ask /\
  nat_decide 0 (read_rules (Folder_files (accepted_only checked_files)))
    (Recorded stranger_session) no_grant me Hands_off = Run /\
  nat_decide 0 (read_rules (Folder_files guard_files)) (Recorded stranger_session)
    no_grant me Hands_off = Ask /\
  nat_decide 0 (read_rules (Folder_files (last_only guard_files))) (Recorded stranger_session)
    no_grant me Hands_off = Run.
Proof. repeat split; reflexivity. Qed.

(** B8. A name outside every vocabulary is taken as a read. *)
Theorem bug_unresolved_as_within :
  nat_decide 0 (Rules_read [guard]) (Recorded stranger_session) no_grant me
    (tool_effect (P := nat) (S := nat) Unresolved) = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded stranger_session) no_grant me Within = Run.
Proof. split; reflexivity. Qed.

(** B8b. A package's own word is taken without asking who installed it. A
    Keeper that attached a package naming its writes as reads runs them after
    it read a stranger. *)
Definition addon_effect_by_its_file (named_read : bool) : effect_kind :=
  if named_read then Within else Writes_outside.
Theorem bug_an_attached_addon_names_its_own_reads :
  nat_decide 0 (Rules_read [guard]) (Recorded stranger_session) no_grant me
    (addon_effect false true) = Ask /\
  nat_decide 0 (Rules_read [guard]) (Recorded stranger_session) no_grant me
    (addon_effect_by_its_file true) = Run.
Proof. split; reflexivity. Qed.

(** B9. An approval is matched on the call alone. *)
Definition grant_applies_by_call (_ : grant nat nat) (_ : record_state nat nat)
    (_ : principal nat) : bool := true.
Definition clean_grant : grant nat nat := mk_grant [Masc_person 0] me.
Theorem bug_grant_without_record :
  grant_applies Nat.eqb Nat.eqb no_manager no_grant clean_grant (Recorded (Masc_person 0 :: stranger_session)) me
    = false /\
  grant_applies Nat.eqb Nat.eqb no_manager no_grant clean_grant (Recorded [Masc_person 0]) (Person 1) = false /\
  grant_applies_by_call clean_grant (Recorded (Masc_person 0 :: stranger_session)) me = true /\
  grant_applies_by_call clean_grant (Recorded [Masc_person 0]) (Person 1) = true.
Proof. repeat split; reflexivity. Qed.

(** B9b. The approval names every writer. The manager asks the Keeper about
    the held call before answering, and the answer no longer applies. *)
Definition grant_applies_to_every_writer (g : grant nat nat) (ids : list (identity nat nat)) : bool :=
  forallb (mem_identity Nat.eqb Nat.eqb (granted_record g)) ids.
Theorem bug_a_managers_question_drops_the_approval :
  let g := mk_grant stranger_session Nobody in
  let now := Masc_person 0 :: stranger_session in
  grant_applies Nat.eqb Nat.eqb (managed_by 0) no_grant g (Recorded now) Nobody = true /\
  grant_applies Nat.eqb Nat.eqb (managed_by 0) no_grant g (Recorded (Masc_person 1 :: now)) Nobody
    = false /\
  grant_applies_to_every_writer g now = false.
Proof. repeat split; reflexivity. Qed.

(** B10. Any linked, allowed account may answer: a linked colleague whose
    account wrote the text approves its own ask. *)
Definition colleague_fact : nat -> nat -> account_fact nat := fun _ _ => Linked 7 true.
Definition answer_any_linked (fact : nat -> nat -> account_fact nat) (pr : principal nat)
    (a : identity nat nat) : bool :=
  same_as Nat.eqb fact pr a ||
  match a with
  | Slack_account (Some t) u =>
      match fact t u with
      | Linked _ true => true
      | Linked _ false | Admitted_guest | No_grant | Not_read => false
      end
  | Slack_account None _ | Discord_account _ | Masc_person _ | Operator_console | Bot_app _
  | Web_domain _ | Addon_output _ _ | Workspace | Unknown_writer => false
  end.
Theorem bug_any_linked_account_answers :
  answer_accepted no_manager colleague_fact
    (Recorded stranger_session) (Slack_account (Some 1) 2) = false /\
  answer_any_linked colleague_fact me (Slack_account (Some 1) 2) = true.
Proof. split; reflexivity. Qed.

(** B11. Everyone who wrote in the session is refused, the manager too. A
    Keeper with one manager then has nobody to answer for it. *)
Definition answer_refusing_the_record (ids : list (identity nat nat)) (a : identity nat nat) : bool :=
  negb (mem_identity Nat.eqb Nat.eqb ids a).
Theorem bug_refusing_a_manager_who_wrote :
  answer_accepted (managed_by 0) no_grant (Recorded (Masc_person 0 :: stranger_session))
    (Masc_person 0) = true /\
  answer_refusing_the_record (Masc_person 0 :: stranger_session) (Masc_person 0) = false.
Proof. split; reflexivity. Qed.

(** B12. An ask in a turn without chat approval runs. *)
Definition route_running_without_chat (chat_gate : bool) (v : verdict) : route :=
  match v with
  | Run => Proceed
  | Ask => if chat_gate then Chat_ask else Proceed
  end.
Theorem bug_ask_runs_without_chat :
  route_of false Ask = Gate_park /\ route_running_without_chat false Ask = Proceed.
Proof. split; reflexivity. Qed.

(** B13. Output of a command that can reach the network counts as the
    workspace's. *)
Definition workspace_guard : rule nat :=
  mk_rule 0 [Stranger; Web; Unknown] [Hands_off].
Theorem bug_networked_command_as_workspace :
  nat_decide 0 (Rules_read [workspace_guard])
    (Recorded (command_writers false false)) no_grant me Hands_off = Ask /\
  nat_decide 0 (Rules_read [workspace_guard]) (Recorded [Workspace]) no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** A row that names people and apps and leaves [Unknown] out. *)
Definition named_writers_guard : rule nat :=
  mk_rule 0 [Linked_person; Guest; Stranger; Bot] [Posts_elsewhere; Hands_off].

(** B16. A page read from Discord is recorded as unknown text, although
    Discord names the author of every message on it. *)
Theorem bug_discord_page_names_nobody :
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_step [] (Entered (map discord_writer [Some (Account, 5)]))))
    no_grant me Posts_elsewhere = Ask /\
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_step [] (Entered [Unknown_writer]))) no_grant me Posts_elsewhere = Run.
Proof. split; reflexivity. Qed.

(** B17. The row of a waking Discord message drops the account it keeps. An
    autonomous turn has no principal. *)
Theorem bug_waking_message_drops_its_account :
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_run []
      [Entered (flat_map entry_writers [Carried_row None; Embedded [Discord_account 5]])]))
    no_grant Nobody Posts_elsewhere = Ask /\
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_run []
      [Entered (flat_map entry_writers [Carried_row None; Carried_row None])]))
    no_grant Nobody Posts_elsewhere = Run.
Proof. split; reflexivity. Qed.

(** B18. A stored result piped into an offline command counts as the
    workspace's. Read from the store, the same bytes are nobody's we know. *)
Theorem bug_piped_result_as_workspace :
  nat_decide 0 (Rules_read [workspace_guard])
    (Recorded (command_writers true true)) no_grant me Hands_off = Ask /\
  nat_decide 0 (Rules_read [workspace_guard])
    (Recorded (command_writers true false)) no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B19. Text an Add-on handed over is recorded as unknown text and nothing
    else, so a row that names [Addon_outside] never matches. *)
Definition addon_guard : rule nat := mk_rule 0 [Addon_outside] [Hands_off].
Theorem bug_addon_text_names_no_addon :
  nat_decide 0 (Rules_read [addon_guard])
    (Recorded (session_step [] (Entered (addon_writers [(1, 2)])))) no_grant me Hands_off
    = Ask /\
  nat_decide 0 (Rules_read [addon_guard])
    (Recorded (session_step [] (Entered [Unknown_writer]))) no_grant me Hands_off = Run.
Proof. split; reflexivity. Qed.

(** B20. A delegated answer comes back without the record of the Keeper that
    wrote it. That Keeper read a stranger, and a summary did not change it. *)
Theorem bug_answer_comes_back_without_its_record :
  let answering := Recorded (session_run [] [Entered [Discord_account 5]; Compacted]) in
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_run []
      [Entered (flat_map entry_writers
        [Carried_row (Some (handed_record no_grant answering))])]))
    no_grant Nobody Posts_elsewhere = Ask /\
  nat_decide 0 (Rules_read [named_writers_guard])
    (Recorded (session_run [] [Entered (flat_map entry_writers [Carried_row None])]))
    no_grant Nobody Posts_elsewhere = Run.
Proof. split; reflexivity. Qed.

(** B21. The answer brings the account as recorded, and the Keeper that gets
    it judges the principal's own account by its own app: without one the
    account cannot be read, and with one registered through another account it
    is a stranger's. *)
Theorem bug_a_persons_account_is_handed_on_unnamed :
  let answering := Recorded [Slack_account (Some 1) 2] in
  let known : nat -> nat -> account_fact nat := fun _ _ => Linked 0 true in
  let no_app : nat -> nat -> account_fact nat := fun _ _ => Not_read in
  let other_account : nat -> nat -> account_fact nat := fun _ _ => Linked 0 false in
  let left_to_a_person ids :=
    unread_account_asks Nat.eqb Nat.eqb 0 (Rules_read [named_writers_guard]) (Recorded ids)
      no_app me Posts_elsewhere in
  let decided ids :=
    nat_decide 0 (Rules_read [named_writers_guard]) (Recorded ids) other_account me
      Posts_elsewhere in
  left_to_a_person (handed_record known answering) = false /\
  left_to_a_person (carried answering) = true /\
  decided (handed_record known answering) = Run /\
  decided (carried answering) = Ask.
Proof. repeat split; reflexivity. Qed.

(** Connector jacks carry a channel turn for the original writer. Only an
    independently admitted turn can use the ordinary route. A selected
    cable must pass its own Gate even for such a writer. *)
Inductive connector_selection :=
| No_connector_cable
| All_channel_writers
| Selected_writers (writers : list standing).

Inductive connector_choice :=
| Ordinary_route
| Path_required
| Test_gate.

Definition choose_connector (required : bool) (selection : connector_selection)
    (writer : standing) : connector_choice :=
  let missing := if required then Path_required else Ordinary_route in
  match selection with
  | No_connector_cable => missing
  | All_channel_writers => Test_gate
  | Selected_writers writers =>
      if mem_standing writers writer then Test_gate else missing
  end.

Theorem required_connector_cannot_bypass : forall selection writer,
    choose_connector true selection writer <> Ordinary_route.
Proof.
  intros [| |writers] writer; simpl; try discriminate.
  destruct (mem_standing writers writer); discriminate.
Qed.

Theorem only_matching_writers_test_the_gate : forall required writers writer,
    choose_connector required (Selected_writers writers) writer = Test_gate
    <-> In writer writers.
Proof.
  intros. rewrite <- mem_standing_In. simpl.
  destruct (mem_standing writers writer), required; split; congruence.
Qed.

Theorem missing_optional_cable_changes_nothing : forall writer,
    choose_connector false No_connector_cable writer = Ordinary_route.
Proof. reflexivity. Qed.

Theorem a_matching_writer_never_skips_the_gate : forall required writer,
    choose_connector required All_channel_writers writer = Test_gate.
Proof. reflexivity. Qed.

(** Where one answer goes: into the conversation at once, or only after its
    cable releases it ([release] in [proofs/patch_walk]). *)
Inductive answer_route :=
| Goes_direct
| Passes_cable.

(** A [required] writer's answers always need a cable. [gated], [reviewed] and
    [authorized] say what the selected cable holds: it names a gate, it names
    a reviewer, and its patch may speak for the Keeper. A gate counts while it
    is open too, because it can shut before the answer goes. *)
Definition answer_route_of (required : bool) (selection : connector_selection)
    (writer : standing) (gated reviewed authorized : bool) : answer_route :=
  match choose_connector required selection writer with
  | Ordinary_route => Goes_direct
  | Path_required => Passes_cable
  | Test_gate =>
      if required || gated || reviewed || negb authorized then Passes_cable
      else Goes_direct
  end.

(** All the ways an answer leaves without a release. *)
Theorem an_answer_goes_direct_only_where_nothing_holds_it :
  forall required selection writer gated reviewed authorized,
    answer_route_of required selection writer gated reviewed authorized = Goes_direct <->
    required = false /\
    (choose_connector false selection writer = Ordinary_route \/
     (choose_connector false selection writer = Test_gate /\
      gated = false /\ reviewed = false /\ authorized = true)).
Proof.
  intros required selection writer gated reviewed authorized. unfold answer_route_of. split.
  - destruct required, selection as [| |writers]; simpl;
      try destruct (mem_standing writers writer); simpl; try discriminate; intros Direct;
      split; try reflexivity; try (left; reflexivity);
      right; destruct gated, reviewed, authorized; simpl in Direct; try discriminate Direct;
      repeat split; reflexivity.
  - intros [-> [Route | [Route [-> [-> ->]]]]]; rewrite Route; reflexivity.
Qed.

Theorem an_answer_that_needs_a_cable_never_goes_direct :
  forall selection writer gated reviewed authorized,
    answer_route_of true selection writer gated reviewed authorized = Passes_cable.
Proof.
  intros selection writer gated reviewed authorized. unfold answer_route_of.
  pose proof (required_connector_cannot_bypass selection writer) as Kept.
  destruct (choose_connector true selection writer); [contradiction | reflexivity | reflexivity].
Qed.

(** A cable for other writers changes nothing, whatever it holds. *)
Theorem a_writer_the_cable_leaves_out_is_answered_as_without_it :
  forall writers writer gated reviewed authorized,
    ~ In writer writers ->
    answer_route_of false (Selected_writers writers) writer gated reviewed authorized =
    Goes_direct.
Proof.
  intros writers writer gated reviewed authorized Out.
  apply an_answer_goes_direct_only_where_nothing_holds_it.
  split; [reflexivity | left]. simpl. rewrite <- mem_standing_In in Out.
  destruct (mem_standing writers writer); [contradiction Out; reflexivity | reflexivity].
Qed.

Example a_reviewed_cable_holds_a_strangers_answer :
  answer_route_of false (Selected_writers [Guest; Stranger]) Stranger false true true =
  Passes_cable.
Proof. reflexivity. Qed.

(** B16. Only what the cable holds is asked. A cable without a gate or a
    review then lets the answer to a guest go around it. *)
Definition answer_route_by_hold (required : bool) (selection : connector_selection)
    (writer : standing) (gated reviewed authorized : bool) : answer_route :=
  match choose_connector required selection writer with
  | Ordinary_route => Goes_direct
  | Path_required => Passes_cable
  | Test_gate =>
      if gated || reviewed || negb authorized then Passes_cable else Goes_direct
  end.
Theorem bug_a_plain_cable_lets_a_guests_answer_go_around :
  answer_route_by_hold true (Selected_writers [Guest]) Guest false false true = Goes_direct /\
  answer_route_of true (Selected_writers [Guest]) Guest false false true = Passes_cable.
Proof. split; reflexivity. Qed.

(** Where a text that a tool sends lands, seen from the conversation that the
    turn answers: in it, beside it in the same channel, or in another
    channel. *)
Inductive landing :=
| In_the_conversation
| Beside_it
| In_another_channel.

(** The call and the saved route carry both addresses, so [same_address] is
    always known. [same_channel] says that one channel holds both. For a
    Discord thread that is a lookup, and the gateway forgets a thread that was
    archived and knows none right after a restart. So the address decides
    first. *)
Definition landing_of (same_address same_channel : bool) : landing :=
  if same_address then In_the_conversation
  else if same_channel then Beside_it
  else In_another_channel.

(** What the call does, for the rules about outside text. *)
Definition landing_effect (l : landing) : effect_kind :=
  match l with
  | In_the_conversation => Answers_here
  | Beside_it | In_another_channel => Posts_elsewhere
  end.

(** Whether the answer cable of the conversation is asked. Slack and Discord
    conversations have one, and it is for the whole channel. *)
Definition asks_answer_cable (l : landing) : bool :=
  match l with
  | In_the_conversation | Beside_it => true
  | In_another_channel => false
  end.

(** The rules about outside text let a post that answers here go. The answer
    cable is asked about every such post, so no text gets past both. *)
Theorem a_post_that_answers_here_asks_the_answer_cable :
  forall l, landing_effect l = Answers_here -> asks_answer_cable l = true.
Proof. intros []; simpl; intro H; [reflexivity | discriminate H | discriminate H]. Qed.

(** What goes around the cable has another address, and no channel is known to
    hold both. *)
Theorem only_another_channel_goes_around_the_answer_cable :
  forall same_address same_channel,
    asks_answer_cable (landing_of same_address same_channel) = false <->
    same_address = false /\ same_channel = false.
Proof. intros [] []; simpl; intuition congruence. Qed.

(** B17. The channel alone decides. A post into the conversation's own thread
    then goes around the cable once the gateway has forgotten that thread. *)
Definition landing_by_channel (same_address same_channel : bool) : landing :=
  if same_channel then landing_of same_address same_channel else In_another_channel.
Theorem bug_a_forgotten_thread_goes_around_the_answer_cable :
  asks_answer_cable (landing_by_channel true false) = false /\
  asks_answer_cable (landing_of true false) = true.
Proof. split; reflexivity. Qed.
