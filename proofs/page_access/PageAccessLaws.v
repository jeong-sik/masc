(** Whose requests a page of an add-on worker answers.

    Some workers serve a page on this computer: the camera's controls, or the
    screen of a TRPG table. Every site that the operator has open can send
    requests to it, so the server answers its own page only. Another site can
    lead the operator to the page, and nothing more.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layers 4 and 10. *)

From Stdlib Require Import Bool List String.
Import ListNotations.

Inductive purpose :=
  | Look  (** Reads the page or the state. *)
  | Act.  (** Reports an event. *)

(** The method of a request. *)
Inductive meth := Get | Post | Other.

(** What a request asks for, where a page also reports events. The method alone
    says it, so nothing that reports an event is let in as a look. Another method
    asks for nothing. *)
Definition asks_to (how : meth) : option purpose :=
  match how with
  | Get => Some Look
  | Post => Some Act
  | Other => None
  end.

(** What a request says about itself: its path, and all the values that it
    gives for each header. *)
Record caller := {
  path : string;
  host : list string;
  origin : list string;
  site : list string;  (** Sec-Fetch-Site *)
  mode : list string;  (** Sec-Fetch-Mode *)
  destination : list string;  (** Sec-Fetch-Dest *)
  user : list string }.  (** Sec-Fetch-User *)

(** The header is given once, with this value. *)
Definition only (value : string) (given : list string) : bool :=
  match given with
  | [] => false
  | one :: rest => match rest with [] => String.eqb one value | _ :: _ => false end
  end.

(** The operator followed a link to the page. *)
Definition followed_link (why : purpose) (c : caller) : bool :=
  match why with
  | Look =>
      String.eqb (path c) "/" && only "navigate" (mode c) && only "document" (destination c)
      && only "?1" (user c)
  | Act => false
  end.

(** The page itself asks, or the operator typed the address. An old browser
    names no site, and a read names no origin. *)
Definition own_page (server : string) (why : purpose) (c : caller) : bool :=
  match origin c with
  | [] => match why with Look => true | Act => false end
  | _ :: _ => only ("http://" ++ server) (origin c)
  end
  && match site c with
     | [] => true
     | _ :: _ => only "none" (site c) || only "same-origin" (site c)
     end.

(** [server]: one name of this worker's address, with the port. *)
Definition asks_here (server : string) (why : purpose) (c : caller) : bool :=
  only server (host c) && (followed_link why c || own_page server why c).

(** [names]: every name of this worker's address, each with the port. *)
Definition answered (names : list string) (why : purpose) (c : caller) : bool :=
  existsb (fun server => asks_here server why c) names.

(** ---- What holds ---- *)

Lemma only_that : forall value given, only value given = true -> given = [value].
Proof.
  intros value [|one [|two rest]] H; try discriminate H.
  apply String.eqb_eq in H. subst. reflexivity.
Qed.

Lemma by_one_name : forall names why c, answered names why c = true ->
  exists name, In name names /\ host c = [name] /\ (followed_link why c || own_page name why c) = true.
Proof.
  intros names why c H. unfold answered in H. apply existsb_exists in H. destruct H as [name [I H]].
  unfold asks_here in H. apply andb_true_iff in H. destruct H as [Hhost H]. exists name.
  split; [exact I |]. split; [apply only_that; exact Hhost | exact H].
Qed.

(** A name that leads to this computer from outside is not a name of this
    worker's address. *)
Theorem another_name_gets_no_answer : forall names why c, answered names why c = true ->
  exists name, In name names /\ host c = [name].
Proof.
  intros names why c H. destruct (by_one_name names why c H) as [name [I [Hhost _]]]. exists name. split; assumption.
Qed.

(** A request that names another origin, or no origin, reports nothing. *)
Theorem only_the_page_itself_acts : forall names c, answered names Act c = true ->
  exists name, In name names /\ host c = [name] /\ origin c = [("http://" ++ name)%string].
Proof.
  intros names c H. destruct (by_one_name names Act c H) as [name [I [Hhost Hown]]]. exists name.
  split; [exact I |]. split; [exact Hhost |]. cbn [followed_link orb] in Hown. unfold own_page in Hown.
  apply andb_true_iff in Hown. destruct Hown as [Horigin _].
  destruct (origin c) as [|one rest]; [discriminate Horigin |]. apply only_that. exact Horigin.
Qed.

(** Another site can lead the operator to the page. It reads nothing else. *)
Theorem another_site_only_leads_to_the_page : forall names why c, answered names why c = true ->
  (site c <> [] /\ site c <> ["none"%string] /\ site c <> ["same-origin"%string]) \/
  (origin c <> [] /\ forall name, In name names -> origin c <> [("http://" ++ name)%string]) ->
  why = Look /\ path c = "/"%string /\ mode c = ["navigate"%string] /\ user c = ["?1"%string].
Proof.
  intros names why c H Hother. destruct (by_one_name names why c H) as [name [I [_ Hpage]]].
  apply orb_true_iff in Hpage. destruct Hpage as [Hlink | Hown].
  - destruct why; [| discriminate Hlink]. unfold followed_link in Hlink.
    apply andb_true_iff in Hlink. destruct Hlink as [Hlink Huser]. apply andb_true_iff in Hlink. destruct Hlink as [Hlink _].
    apply andb_true_iff in Hlink. destruct Hlink as [Hpath Hmode].
    apply String.eqb_eq in Hpath. apply only_that in Hmode, Huser. repeat split; assumption.
  - exfalso. unfold own_page in Hown. apply andb_true_iff in Hown. destruct Hown as [Horigin Hsite].
    destruct Hother as [[Hs [Hnone Hsame]] | [Ho Hnames]].
    + destruct (site c) as [|one rest]; [exact (Hs eq_refl) |].
      apply orb_true_iff in Hsite. destruct Hsite as [E | E]; apply only_that in E; [exact (Hnone E) | exact (Hsame E)].
    + destruct (origin c) as [|one rest]; [exact (Ho eq_refl) |]. apply only_that in Horigin. exact (Hnames name I Horigin).
Qed.
