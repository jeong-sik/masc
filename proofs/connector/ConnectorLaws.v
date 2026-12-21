(** Slack account links identify people. Only a Keeper-scoped OAuth
    registration can establish its owner. A later link never replaces it. *)
Inductive binding := Vacant | Same_account | Different_account.
Inductive registration := Bind | Refuse.
Definition register (manager : bool) (previous : binding) : registration :=
  match manager, previous with
  | true, Vacant | true, Same_account => Bind
  | true, Different_account | false, _ => Refuse
  end.

(** The owner link and grant have independent revocation histories. *)
Inductive invitation := No_code | Another_owner_link | Held | Current.
Definition guest_permitted (owner_active : bool) (grant : invitation) : bool :=
  match owner_active, grant with
  | true, Current => true
  | true, No_code | true, Another_owner_link | true, Held | false, _ => false
  end.

(** No implicit owner on an unreadable or disabled installation. Only a
    guest turn enters the isolated session. No other owner surface does. *)
Inductive role := Owner | Code_guest | Outside.
Inductive surface := Conversation | Observation | Management.
Inductive route := Owner_turn | Isolated_reply | Decline.
Definition route_for (who : role) (where_ : surface) : route :=
  match who, where_ with
  | Owner, _ => Owner_turn
  | Code_guest, Conversation => Isolated_reply
  | Code_guest, Observation | Code_guest, Management | Outside, _ => Decline
  end.

(** Old work cannot use an invitation issued after revocation. *)
Definition resume_guest (who : role) (same_grant : bool) : bool :=
  match route_for who Conversation with
  | Isolated_reply => same_grant
  | Owner_turn | Decline => false
  end.

Theorem first_owner m b :
  register m b = Bind <-> m = true /\ b <> Different_account.
Proof. destruct m, b; simpl; intuition discriminate. Qed.

Theorem no_takeover m : register m Different_account = Refuse.
Proof. destruct m; reflexivity. Qed.

Theorem invitation_exact a g :
  guest_permitted a g = true <-> a = true /\ g = Current.
Proof. destruct a, g; simpl; intuition discriminate. Qed.

Theorem owner_only p s : route_for p s = Owner_turn <-> p = Owner.
Proof. destruct p, s; simpl; intuition discriminate. Qed.

Theorem guest_only p s :
  route_for p s = Isolated_reply <-> p = Code_guest /\ s = Conversation.
Proof. destruct p, s; simpl; intuition discriminate. Qed.

Theorem no_outside s : route_for Outside s = Decline.
Proof. reflexivity. Qed.

Theorem no_guest_management p :
  route_for p Management <> Decline -> p = Owner.
Proof. destruct p; simpl; intuition. Qed.

Theorem exact_grant p g :
  resume_guest p g = true <-> p = Code_guest /\ g = true.
Proof. destruct p, g; simpl; intuition discriminate. Qed.
