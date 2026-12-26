(** Who can read a Slack conversation, as far as the host may tell a judge.

    A judge decides whether a Keeper's post may go out. What it is told about
    the place must not make the place look smaller than it is. The host asks
    Slack about the conversation, and Slack leaves out a field that does not
    apply or that it does not say. A field that is left out is never read as
    "no" here: the judge is then told nothing about it.

    The OCaml side reads the fields from Slack's [conversations.info] and
    writes what these functions return into the judge's question
    ([lib/keeper/keeper_call_destination.ml]). *)

From Stdlib Require Import Bool.

(** The fields of the answer that say who can read. [None]: left out. *)
Record answer := Answer
  { is_im : option bool
  ; is_mpim : option bool
  ; is_private : option bool
  ; is_ext_shared : option bool
  ; is_pending_ext_shared : option bool
  }.

Inductive kind :=
  | Direct_message
  | Group_message
  | Private_channel
  | Public_channel.

Definition said_yes (field : option bool) : bool :=
  match field with
  | Some said => said
  | None => false
  end.

(** Slack calls both message kinds private too, so they are looked at first.
    [None]: the answer does not tell a private channel from a public one. *)
Definition kind_of (a : answer) : option kind :=
  if said_yes (is_im a) then Some Direct_message
  else if said_yes (is_mpim a) then Some Group_message
  else
    match is_private a with
    | Some true => Some Private_channel
    | Some false => Some Public_channel
    | None => None
    end.

(** Whether people of another organisation read it. An invitation that waits
    for the other side counts: they read the post once they accept. *)
Definition other_organizations (a : answer) : option bool :=
  match is_ext_shared a, is_pending_ext_shared a with
  | Some true, (Some _ | None) => Some true
  | (Some false | None), Some true => Some true
  | Some false, Some false => Some false
  | Some false, None => None
  | None, (Some false | None) => None
  end.

(** Whether the other side of a direct message is the Keeper's owner. [same]
    compares two accounts of the workspace. [other_side]: whom Slack names.
    [owner]: the account that the owner registered. An owner who registered
    none may be the very person Slack names, so without either account the
    judge is told nothing. The same goes for the owner's account in a
    conversation with another organisation: it may be somebody else's there. *)
Definition with_owner {account : Type} (same : account -> account -> bool)
    (a : answer) (other_side owner : option account) : option bool :=
  match other_side, owner with
  | Some person, Some registered =>
      if same person registered
      then if said_yes (other_organizations a) then None else Some true
      else Some false
  | Some _, None => None
  | None, (Some _ | None) => None
  end.

(** * The conversation as it is *)

Record conversation := Conversation
  { its_kind : kind
  ; shared : bool
  ; about_to_be_shared : bool
  }.

(** Every field that Slack gives is true of the conversation. Which fields it
    gives is left open. *)
Definition describes (c : conversation) (a : answer) : Prop :=
  (is_im a = Some true -> its_kind c = Direct_message)
  /\ (is_mpim a = Some true -> its_kind c = Group_message)
  /\ (is_private a = Some true -> its_kind c <> Public_channel)
  /\ (forall said, is_ext_shared a = Some said -> shared c = said)
  /\ (forall said, is_pending_ext_shared a = Some said -> about_to_be_shared c = said).

(** The people who are in the conversation read it, whatever the judge is
    told. These are the others who may. Workspaces of one organisation can
    share a public channel. Slack's [is_org_shared] is not looked at, so every
    public channel is told as one that the whole organisation reads. *)
Inductive reader :=
  | Anyone_in_the_organization
  | Another_organization.

Definition reads (c : conversation) (who : reader) : bool :=
  match who with
  | Anyone_in_the_organization =>
      match its_kind c with
      | Public_channel => true
      | Direct_message | Group_message | Private_channel => false
      end
  | Another_organization => shared c || about_to_be_shared c
  end.

Inductive told := Reads | Does_not_read | Nothing_said.

Definition told_by_kind (k : option kind) : told :=
  match k with
  | Some Public_channel => Reads
  | Some (Direct_message | Group_message | Private_channel) => Does_not_read
  | None => Nothing_said
  end.

Definition told_by_sharing (others : option bool) : told :=
  match others with
  | Some true => Reads
  | Some false => Does_not_read
  | None => Nothing_said
  end.

Definition the_judge_is_told (a : answer) (who : reader) : told :=
  match who with
  | Anyone_in_the_organization => told_by_kind (kind_of a)
  | Another_organization => told_by_sharing (other_organizations a)
  end.

(** * What holds *)

(** Whatever Slack leaves out, nobody who reads the conversation is told to
    the judge as someone who does not. *)
Theorem no_reader_is_hidden_from_the_judge :
  forall c a who,
    describes c a -> reads c who = true -> the_judge_is_told a who <> Does_not_read.
Proof.
  intros [k ext pending] [im mpim private_ ext_said pending_said] who
    (Him & Hmpim & Hprivate & Hext & Hpending) Hreads.
  destruct who; cbn in *.
  - destruct k; try discriminate Hreads.
    unfold kind_of; cbn.
    destruct im as [[|]|]; cbn; [ discriminate (Him eq_refl) | | ];
      (destruct mpim as [[|]|]; cbn; [ discriminate (Hmpim eq_refl) | | ]);
      (destruct private_ as [[|]|]; cbn;
        [ now elim (Hprivate eq_refl) | discriminate | discriminate ]).
  - unfold other_organizations; cbn.
    destruct ext_said as [[|]|]; destruct pending_said as [[|]|]; cbn; try discriminate.
    rewrite (Hext false eq_refl), (Hpending false eq_refl) in Hreads.
    discriminate Hreads.
Qed.

Definition is_kind (k wanted : kind) : bool :=
  match k, wanted with
  | Direct_message, Direct_message
  | Group_message, Group_message
  | Private_channel, Private_channel
  | Public_channel, Public_channel => true
  | (Direct_message | Group_message | Private_channel | Public_channel), _ => false
  end.

(** The answer that leaves nothing out. *)
Definition said_in_full (c : conversation) : answer :=
  {| is_im := Some (is_kind (its_kind c) Direct_message)
   ; is_mpim := Some (is_kind (its_kind c) Group_message)
   ; is_private := Some (negb (is_kind (its_kind c) Public_channel))
   ; is_ext_shared := Some (shared c)
   ; is_pending_ext_shared := Some (about_to_be_shared c)
  |}.

(** Saying nothing would hide no reader either. An answer that leaves nothing
    out tells the judge the kind and the sharing as they are. *)
Theorem a_full_answer_is_told_as_it_is :
  forall c,
    kind_of (said_in_full c) = Some (its_kind c)
    /\ other_organizations (said_in_full c) = Some (shared c || about_to_be_shared c).
Proof. intros [[] [] []]; split; reflexivity. Qed.

(** The judge reads "with the owner" only of the account that the owner
    registered, and never of a conversation that another organisation is in. *)
Theorem with_the_owner_means_the_registered_account :
  forall (account : Type) (same : account -> account -> bool) a other_side owner,
    with_owner same a other_side owner = Some true ->
    exists person registered,
      other_side = Some person /\ owner = Some registered
      /\ same person registered = true /\ other_organizations a <> Some true.
Proof.
  intros account same a [person|] [registered|] Howner;
    unfold with_owner in Howner; try discriminate Howner.
  destruct (same person registered) eqn:Hsame; [| discriminate Howner].
  destruct (other_organizations a) as [[|]|] eqn:Hothers; cbn in Howner;
    try discriminate Howner;
    exists person, registered; repeat split; try assumption; discriminate.
Qed.

(** It reads "not with the owner" only of somebody whose account is not the one
    that the owner registered. *)
Theorem not_with_the_owner_is_no_guess :
  forall (account : Type) (same : account -> account -> bool) a other_side owner,
    with_owner same a other_side owner = Some false ->
    exists person registered,
      other_side = Some person /\ owner = Some registered
      /\ same person registered = false.
Proof.
  intros account same a [person|] [registered|] Howner;
    unfold with_owner in Howner; try discriminate Howner.
  destruct (same person registered) eqn:Hsame.
  - destruct (said_yes (other_organizations a)); discriminate Howner.
  - exists person, registered. repeat split; assumption.
Qed.

(** * What went wrong without them *)

(** Reading a field that Slack left out as "no". *)
Definition others_when_silence_is_no (a : answer) : option bool :=
  Some (said_yes (is_ext_shared a) || said_yes (is_pending_ext_shared a)).

Theorem bug_silence_read_as_no_hides_another_organization :
  exists c a,
    describes c a /\ reads c Another_organization = true
    /\ told_by_sharing (others_when_silence_is_no a) = Does_not_read.
Proof.
  exists (Conversation Private_channel false true),
    (Answer (Some false) (Some false) (Some true) (Some false) None).
  repeat split; try discriminate.
  intros said Hsaid. now injection Hsaid.
Qed.
