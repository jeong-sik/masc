From MascConnector Require Import ConnectorLaws.
From MascOutsideText Require OutsideTextLaws.
Module W := OutsideTextLaws.

(** Even if a caller supplies a principal, a code grant cannot certify
    that Slack writer as the principal of an owner turn. *)
Theorem guest_writer {P S : Type} (eqb : P -> P -> bool)
    (managers : W.managers P)
    (principal : W.principal P) (team user : S) active grant :
  let fact := fun _ _ : S =>
    if guest_permitted active grant then W.Admitted_guest else W.No_grant in
  W.standing_of eqb managers fact principal (W.Slack_account (Some team) user) =
    Some (if guest_permitted active grant then W.Guest else W.Stranger).
Proof. destruct principal, active, grant; reflexivity. Qed.
