(** The radio station's two private ports. The host supplies the port and
    the Keeper's identity. The arguments of a tool grant neither. *)

From Stdlib Require Import Bool.

Inductive caller := Operator | Keeper | Unverified.
Inductive desk := Settings | Voices | Configure | Listeners | Shifts | Request_reply | Newsroom.
Inductive admission :=
| Invalid_caller
| Busy
| Unknown_tool
| Operator_only
| Unexpected_delivery
| Receive (which : desk).

Definition private_desk (d : desk) : bool :=
  match d with
  | Settings | Voices | Configure => true
  | Listeners | Shifts | Request_reply | Newsroom => false
  end.

(** None of these tools consumes a webhook delivery. None may proceed
    while the previous controller's last operation is unsettled. *)
Definition offered (keeper pending delivery : bool) (which : option desk) : admission :=
  if pending then Busy else
  match which with
  | None => Unknown_tool
  | Some d =>
      if keeper && private_desk d then Operator_only
      else if delivery then Unexpected_delivery else Receive d
  end.

Definition ask (who : caller) (pending delivery : bool) (which : option desk) : admission :=
  match who with
  | Unverified => Invalid_caller
  | Operator => offered false pending delivery which
  | Keeper => offered true pending delivery which
  end.

Theorem the_two_ports_cannot_be_confused :
  forall who pending delivery which d,
    ask who pending delivery which = Receive d ->
    which = Some d /\ pending = false /\ delivery = false /\
    (who = Operator \/ (who = Keeper /\ private_desk d = false)).
Proof.
  intros who pending delivery which d.
  destruct which as [desk'|].
  - destruct who, pending, delivery, desk'; cbn; intros H; inversion H; subst; auto 8.
  - destruct who, pending; discriminate.
Qed.

Theorem the_operators_pages_are_private :
  forall d, private_desk d = true ->
    ask Keeper false false (Some d) = Operator_only /\
    ask Operator false false (Some d) = Receive d.
Proof. destruct d; cbn; intros; try discriminate; auto. Qed.

Theorem only_a_recipient_may_use_a_delivery :
  forall who pending which d, ask who pending true which <> Receive d.
Proof.
  intros who pending which d H.
  apply the_two_ports_cannot_be_confused in H. destruct H as [_ [_ [E _]]]. discriminate.
Qed.

(** The response to a successful operation. The host observes both
    configuration status and a change of schedule. Only a change
    refreshes the active settings. The two settings pages have a
    separate read-only marker in the host protocol. *)
Inductive edit := No_edit | Preview | Save.
Inductive observation := Reads_only | Observe | Reload.

Definition after_edit (what : edit) : observation :=
  match what with No_edit => Reads_only | Preview => Observe | Save => Reload end.

Definition after_call (d : desk) (what : edit) : observation :=
  match d with
  | Settings | Voices => after_edit what
  | Configure => match what with Save => Reload | No_edit | Preview => Observe end
  | Listeners | Newsroom => Reads_only
  | Shifts | Request_reply => Observe
  end.

Theorem reload_only_after_a_save :
  forall d what, after_call d what = Reload <-> private_desk d = true /\ what = Save.
Proof. destruct d, what; cbn; split; intros; try reflexivity; intuition discriminate. Qed.

Theorem reads_do_not_hide_mutations :
  forall d what, after_call d what = Reads_only <->
    d = Listeners \/ d = Newsroom \/ ((d = Settings \/ d = Voices) /\ what = No_edit).
Proof. destruct d, what; cbn; split; intros; intuition discriminate. Qed.

(** Only a save that reached its effect can have changed the settings.
    A read, a preview and a save of the same bytes need no refresh. *)
Definition refresh (observe : observation) (attempted : bool) : bool :=
  match observe with Reload => attempted | Reads_only | Observe => false end.

Theorem refresh_exactly_the_possible_changes :
  forall d what attempted, refresh (after_call d what) attempted = true <->
    private_desk d = true /\ what = Save /\ attempted = true.
Proof. destruct d, what, attempted; cbn; intuition discriminate. Qed.

Theorem configuration_changes_are_private_and_observed :
  ask Keeper false false (Some Configure) = Operator_only /\
  after_call Configure No_edit = Observe /\
  after_call Configure Save = Reload.
Proof. split; [reflexivity|split; reflexivity]. Qed.

(** A new file can be valid by itself and still conflict with the
    station's pop-ups or timetables. Only status may show the last
    accepted lineup. Its presence cannot establish that a read worked. *)
Inductive settings_problem := File_problem | Lineup_problem | Records_problem.

Definition for_status {A : Type} (issue : settings_problem) (active : option A) : option A :=
  match issue with
  | File_problem | Lineup_problem => active
  | Records_problem => None
  end.

Theorem a_conflict_keeps_the_running_lineup :
  forall (A : Type) (active : option A), for_status Lineup_problem active = active.
Proof. reflexivity. Qed.

Theorem failed_reads_never_show_a_stale_schedule :
  forall (A : Type) (active : option A), for_status Records_problem active = None.
Proof. reflexivity. Qed.

(** A confirmed absence disables an optional service. Failure to read its
    settings can be reported in status but must not admit a new station. *)
Inductive service_report :=
| Report_available (present : bool)
| Warn_unavailable
| Refuse_reload.

Definition service_setting (reload : bool) (setting : option bool) : service_report :=
  match setting with
  | Some present => Report_available present
  | None => if reload then Refuse_reload else Warn_unavailable
  end.

Theorem availability_requires_a_checked_setting : forall reload setting present,
  service_setting reload setting = Report_available present <-> setting = Some present.
Proof.
  intros reload [seen|] present; destruct reload; cbn; split; congruence.
Qed.

Theorem unreadable_settings_do_not_hide_the_station :
  service_setting false None = Warn_unavailable /\
  service_setting true None = Refuse_reload.
Proof. split; reflexivity. Qed.
