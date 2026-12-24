(** Whose requests move the camera, and who is sent the frames of a TRPG table.

    The controls of the camera and the screen of a table are pages of a worker on
    this computer. Any site that the operator has open can send requests to them.

    The camera hears a click that names the worker's epoch and the revision of
    the preview. Both are part of the state that everybody who may look can read,
    so they do not say who clicked. The screen sends its frames to everybody who
    may look. Whose request it is, this suite decides. *)

From Stdlib Require Import Bool List String.
From MascTrpgScreen Require TrpgScreenLaws.
From MascCameraPreview Require CameraPreviewLaws.
From MascPageAccess Require Import PageAccessLaws.
Import ListNotations.
Module T := TrpgScreenLaws.
Module C := CameraPreviewLaws.

(** The browser says that another site sent the request: it names one, or it
    names an origin that is no address of the worker. *)
Definition from_another_site (names : list string) (c : caller) : Prop :=
  (site c <> [] /\ site c <> ["none"%string] /\ site c <> ["same-origin"%string])
  \/ (origin c <> [] /\ forall name, In name names -> origin c <> [("http://" ++ name)%string]).

(** ---- The camera's controls ---- *)

(** One request. [event]: what its body says, when it can be read as an event.
    A start has the new lease that the worker made for it. *)
Record request := { by_method : meth; from : caller; event : option C.event }.

(** The preview after one request. A look at the state lets the clock act, and
    an event is heard. No other route touches the preview. *)
Definition after_a_request (name own : string) (now patience : nat) (p : C.preview) (r : request)
    : C.preview :=
  match asks_to (by_method r) with
  | Some why =>
      if answered [name] why (from r) then
        match why with
        | Look => if String.eqb (path (from r)) "/state" then C.settle now p else p
        | Act =>
            if String.eqb (path (from r)) "/event" then
              match event r with
              | Some said => fst (C.hear own now patience said p)
              | None => p
              end
            else p
        end
      else p
  | None => p
  end.

(** A request does more than let the clock act only when it comes from the page of
    this worker: it was sent to the one address of the worker, and names that
    address as its origin. *)
Theorem only_the_workers_page_speaks_for_the_camera :
  forall name own now patience p r,
    after_a_request name own now patience p r = p
    \/ after_a_request name own now patience p r = C.settle now p
    \/ (host (from r) = [name] /\ origin (from r) = [("http://" ++ name)%string]).
Proof.
  intros name own now patience p r. unfold after_a_request.
  destruct (asks_to (by_method r)) as [[|]|]; [| |left; reflexivity].
  - destruct (answered [name] Look (from r)); [|left; reflexivity].
    destruct (String.eqb (path (from r)) "/state"); [right; left | left]; reflexivity.
  - destruct (answered [name] Act (from r)) eqn:Let; [|left; reflexivity].
    destruct (only_the_page_itself_acts _ _ Let) as (its & Mine & Host & Origin).
    destruct Mine as [<- | []]. right. right. split; [exact Host | exact Origin].
Qed.

(** The camera opens only for a click on that page, on the preview as it is now. *)
Theorem only_a_click_on_that_page_opens_the_camera :
  forall name own now patience p r,
    C.held p = false -> C.held (after_a_request name own now patience p r) = true ->
    host (from r) = [name] /\ origin (from r) = [("http://" ++ name)%string]
    /\ exists lease, event r = Some (C.Start own (C.revision (C.settle now p)) lease).
Proof.
  intros name own now patience p r Free Open. unfold after_a_request in Open.
  destruct (asks_to (by_method r)) as [[|]|]; [| |rewrite Free in Open; discriminate Open].
  - exfalso. destruct (answered [name] Look (from r)); [|rewrite Free in Open; discriminate Open].
    destruct (String.eqb (path (from r)) "/state"); [|rewrite Free in Open; discriminate Open].
    destruct (C.only_a_click_opens_the_camera own now 0 patience C.Time_passes p Free Open) as (lease & Not_a_click).
    discriminate Not_a_click.
  - destruct (answered [name] Act (from r)) eqn:Let; [|rewrite Free in Open; discriminate Open].
    destruct (String.eqb (path (from r)) "/event"); [|rewrite Free in Open; discriminate Open].
    destruct (event r) as [said|]; [|rewrite Free in Open; discriminate Open].
    destruct (only_the_page_itself_acts _ _ Let) as (its & Mine & Host & Origin).
    destruct Mine as [<- | []]. split; [exact Host | split; [exact Origin|]].
    destruct (C.only_a_click_opens_the_camera own now 0 patience (C.Says said) p Free Open) as (lease & Click).
    injection Click as ->. exists lease. reflexivity.
Qed.

(** What another site sends leaves the preview as it is, even when it names the
    epoch, the revision and the lease. *)
Theorem another_site_leaves_the_preview_as_it_is :
  forall name own now patience p r,
    from_another_site [name] (from r) -> after_a_request name own now patience p r = p.
Proof.
  intros name own now patience p r Foreign. unfold after_a_request.
  destruct (asks_to (by_method r)) as [why|]; [|reflexivity].
  destruct (answered [name] why (from r)) eqn:Let; [|reflexivity].
  destruct (another_site_only_leads_to_the_page _ _ _ Let Foreign) as (-> & Path & _).
  rewrite Path. reflexivity.
Qed.

(** ---- The screen of a table ---- *)

Section Watching.
Context {name reason : Type}.
Variable same_name : name -> name -> bool.
Variable same_reason : reason -> reason -> bool.

(** What the stream sends for one request while the worker reads [seen], one after
    the other. A screen has nothing to report, so its worker asks for a look
    whatever the method is. *)
Definition streamed (names : list string) (most last : nat) (seen : list T.served) (c : caller)
    : list (@T.message name reason) :=
  if answered names Look c && String.eqb (path c) "/api/live"
  then snd (T.watched same_name same_reason most (T.opened last) seen)
  else [].

(** Another site is sent nothing: no frame, and not the name of the log. *)
Theorem another_site_is_sent_no_frame :
  forall names most last seen c,
    from_another_site names c -> streamed names most last seen c = [].
Proof.
  intros names most last seen c Foreign. unfold streamed.
  destruct (answered names Look c) eqn:Let; [|reflexivity].
  destruct (another_site_only_leads_to_the_page _ _ _ Let Foreign) as (_ & Path & _).
  rewrite Path. reflexivity.
Qed.
End Watching.

(** ---- The same, in one case ---- *)

Definition the_controls : string := "127.0.0.1:19473".
Definition a_waiting_preview : C.preview := fst (C.ask 0 10 C.Request_preview None C.fresh).
Definition a_click_from (its_origin its_site : list string) : request :=
  {| by_method := Post;
     from := {| path := "/event"; host := [the_controls]; origin := its_origin; site := its_site;
                mode := ["cors"%string]; destination := ["empty"%string]; user := [] |};
     event := Some (C.Start "epoch" 1 "lease") |}.

(** A click on the page opens the camera. The same event from another site, or
    without an origin, does nothing, although the camera alone would hear it. *)
Example the_same_click_from_somewhere_else :
  let from_the_page := a_click_from ["http://127.0.0.1:19473"%string] ["same-origin"%string] in
  let from_elsewhere := a_click_from ["https://other.example"%string] ["cross-site"%string] in
  let unsigned := a_click_from [] [] in
  let after := after_a_request the_controls "epoch" 5 15 a_waiting_preview in
  C.held (after from_the_page) = true
  /\ after from_elsewhere = a_waiting_preview
  /\ after unsigned = a_waiting_preview
  /\ C.held (fst (C.hear "epoch" 5 15 (C.Start "epoch" 1 "lease") a_waiting_preview)) = true.
Proof. repeat split. Qed.

(** Why the method decides, and not each route. A request without an origin may
    look, so a route that took an event for a look would hear it. *)
Example an_event_is_not_let_in_as_a_look :
  let c := from (a_click_from [] []) in
  answered [the_controls] Look c = true /\ asks_to Post = Some Act /\ answered [the_controls] Act c = false.
Proof. repeat split. Qed.

(** The page of a table is sent the newest frame. Another site that asks for the
    same is sent nothing. *)
Example only_the_page_watches :
  let asked_by its_site :=
    {| path := "/api/live"; host := ["localhost:19480"%string]; origin := []; site := [its_site];
       mode := ["cors"%string]; destination := ["empty"%string]; user := [] |} in
  let sent := streamed String.eqb String.eqb ["127.0.0.1:19480"%string; "localhost:19480"%string] 50 0
                [T.Readable "a log"%string 3 1] in
  sent (asked_by "same-origin"%string) = [T.Table "a log"%string 3 1; T.Frames 3 3]
  /\ sent (asked_by "cross-site"%string) = [].
Proof. split; reflexivity. Qed.
