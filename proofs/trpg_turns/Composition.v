(** A campaign by the rules of its ruleset, its scenes and its turns.

    lib/trpg_table folds one log with the three. The scenes say which party
    opens a campaign and what a scene offers, the ruleset gives the hit points
    and counts a round, and the turns say whose turn it is and when it is all
    over. The turns ask for a party that stands and for rounds that are counted
    fairly. Here they get both from the other two, as
    lib/trpg_table/trpg_state.ml hands them over. *)

From Stdlib Require Import Arith Bool BinInt List Lia.
From MascTrpgRules Require TrpgRulesLaws.
From MascTrpgScenes Require TrpgSceneLaws Composition.
From MascTrpgTurns Require TrpgTurnLaws.
Import ListNotations.
Module R := TrpgRulesLaws.
Module S := TrpgSceneLaws.
Module Told := MascTrpgScenes.Composition.
Module T := TrpgTurnLaws.

(** lib/trpg_table/trpg_ending.ml, [same_decision]. *)
Definition same_end (one another : R.decision) : bool :=
  match one, another with
  | R.GoalMet, R.GoalMet => true
  | R.GoalMissed, R.GoalMissed => true
  | R.PartyDown, R.PartyDown => true
  | R.GoalMet, (R.GoalMissed | R.PartyDown) => false
  | R.GoalMissed, (R.GoalMet | R.PartyDown) => false
  | R.PartyDown, (R.GoalMet | R.GoalMissed) => false
  end.

Lemma an_end_is_itself : forall one, same_end one one = true.
Proof. intros []; reflexivity. Qed.

Lemma one_place : forall {A B} (f : A -> B) l a b, NoDup (map f l) -> In a l -> In b l -> f a = f b -> a = b.
Proof.
  intros A B f l a b D. induction l as [| x l IH]; intros Ha Hb E; [destruct Ha |].
  cbn [map] in D. apply NoDup_cons_iff in D. destruct D as [N D].
  destruct Ha as [Ha | Ha]; destruct Hb as [Hb | Hb].
  - congruence.
  - subst x. exfalso. apply N. rewrite E. exact (in_map f l b Hb).
  - subst x. exfalso. apply N. rewrite <- E. exact (in_map f l a Ha).
  - exact (IH D Ha Hb E).
Qed.

Section Campaign.
Context {seat : Type}.
Variable same : seat -> seat -> bool.
Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.
Variable rs : R.ruleset.
(** How hard a check may be, and how many choices a scene offers. *)
Variable checks : R.range.
Variables least many : nat.
(** How many seats the host can be asked for: trpg_seats.ml, [most]. *)
Variable most_seats : nat.

(** The package and the log take no other ruleset: lib/trpg_table/trpg_ruleset.ml,
    [keeps_every_assumption]. *)
Hypothesis kept : R.kept_assumptions rs = [true; true; true; true; true; true; true; true; true].

(** ---- The characters, beside the turns ---- *)

(** What the table keeps of a character: trpg_state.ml, [character]. *)
Record character := Character {
  at_seat : seat;
  plays_for_the_operator : bool;
  scores : list (Z * Z);
  most : Z;
  hp : Z
}.

Definition gone (one : character) : bool := (hp one <=? 0)%Z.

(** What the turns know of it: [turn_member]. *)
Definition member (one : character) : T.member seat :=
  T.Member (at_seat one) (plays_for_the_operator one) (gone one).

(** Everybody sits down with all the hit points that the ruleset gives. *)
Definition sits_down (one : character) : Prop :=
  R.max_hp rs (scores one) = Some (most one) /\ hp one = most one.

(** How the scenes see somebody who opens a campaign: [opening]. *)
Definition sitter (named : character -> bool) (one : character) : S.sitter seat :=
  S.Sitter (at_seat one) (plays_for_the_operator one) (named one) (R.seated rs (scores one)).

Lemma the_first_party_is_seated_well : forall named party says,
  S.opens same most_seats (map (sitter named) party) says = None -> Forall sits_down party -> T.seated_well (map member party).
Proof.
  intros named party says O F. unfold R.kept_assumptions in kept.
  injection kept as Covers _ Named Floor _ _ _ _ _.
  destruct (S.a_campaign_opens_with_what_it_needs same most_seats same_is_equal _ _ O) as [B [_ [D [W [One _]]]]].
  constructor.
  - intros E. apply B. apply map_eq_nil in E. rewrite E. reflexivity.
  - rewrite map_map in *. exact D.
  - intros m n Hm Hn Om On. apply in_map_iff in Hm. destruct Hm as [a [Ea Ha]].
    apply in_map_iff in Hn. destruct Hn as [b [Eb Hb]]. subst m n.
    exact (One (sitter named a) (sitter named b) (in_map _ _ _ Ha) (in_map _ _ _ Hb) Om On).
  - intros m Hm. apply in_map_iff in Hm. destruct Hm as [a [Ea Ha]]. subst m.
    destruct (W (sitter named a) (in_map _ _ _ Ha)) as [_ Fits]. rewrite Forall_forall in F.
    destruct (F a Ha) as [Most Full]. destruct (R.a_seat_sits_standing rs (scores a) Covers Named Floor Fits) as [h [E L]].
    rewrite Most in E. injection E as E. cbn [T.down member]. unfold gone. apply Z.leb_gt. lia.
Qed.

(** ---- A round ---- *)

(** What a round is counted from: the characters before it, the scene, what
    each place at the table declared, and the two tracks after it. *)
Record sheet := Sheet {
  party : list character;
  scene : list Told.choice;
  taken : list R.declaration;
  goal : Z;
  danger : Z
}.

Definition offers (s : sheet) : list R.offer := map Told.stakes (scene s).

Definition hurt (s : sheet) (place : nat) (one : character) : character :=
  Character (at_seat one) (plays_for_the_operator one) (scores one) (most one)
    (R.after (hp one) (most one) (R.wounds (offers s) place (taken s))).

Fixpoint from_place (s : sheet) (place : nat) (before : list character) : list character :=
  match before with
  | [] => []
  | one :: rest => hurt s place one :: from_place s (S place) rest
  end.

(** The characters after the round: [settle]. *)
Definition afterwards (s : sheet) : list character := from_place s 0 (party s).

(** What the turns hear of the round: [step], where the next story is asked for. *)
Definition comes_to (s : sheet) : (seat -> bool) * option R.decision :=
  (fun who => existsb (fun one => same (at_seat one) who && gone one) (afterwards s),
   R.decided rs (map (fun one => negb (gone one)) (afterwards s)) (goal s) (danger s)).

(** A sheet of this table: its characters are the party of the turns, and its
    scene has no flaw. *)
Definition is_of (t : T.table seat R.decision) (s : sheet) : Prop :=
  T.party t = map member (party s) /\
  Forall (fun one => (0 <= hp one <= most one)%Z) (party s) /\
  Told.flaw rs checks least many (scene s) = None.

(** So what the theorems below suppose of [beside] can be met by a ruleset that
    the package takes. *)
Lemma every_table_has_a_sheet : Told.upright rs checks = true -> least <= 2 <= many ->
  S.can_be_told (length (R.abilities rs)) = true -> forall t, exists s, is_of t s.
Proof.
  intros U B Two t. destruct (proj2 (Told.a_scene_can_be_told_with_two_abilities rs checks least many U B) Two) as [offered F].
  exists (Sheet (map (fun m => Character (T.who m) (T.operators m) [] 1 (if T.down m then 0 else 1)) (T.party t)) offered [] 0 0).
  split; [| split; [| exact F]]; cbn [party].
  - rewrite map_map. rewrite <- (map_id (T.party t)) at 1. apply map_ext. intros [w o []]; reflexivity.
  - apply Forall_forall. intros one I. apply in_map_iff in I. destruct I as [m [E _]]. subst one. cbn. destruct (T.down m); lia.
Qed.

Lemma nobody_heals : forall s place one,
  Told.flaw rs checks least many (scene s) = None -> (0 <= hp one <= most one)%Z ->
  (0 <= hp (hurt s place one) <= hp one)%Z.
Proof.
  intros s place one F B. unfold R.kept_assumptions in kept. injection kept as _ _ _ _ Wounds _ _ _ _.
  destruct (R.failed_choices_never_heal rs (offers s) place (taken s) (hp one) (most one) Wounds
    (Told.a_scene_costs_what_is_allowed _ _ _ _ _ F) B) as [L _]. exact L.
Qed.

Lemma hit_points_stay_within : forall s, Told.flaw rs checks least many (scene s) = None -> forall before place,
  Forall (fun one => (0 <= hp one <= most one)%Z) before ->
  Forall (fun one => (0 <= hp one <= most one)%Z) (from_place s place before).
Proof.
  intros s F before. induction before as [| one rest IH]; intros place B; [constructor |].
  apply Forall_cons_iff in B. destruct B as [B Rest]. cbn [from_place]. constructor; [| exact (IH (S place) Rest)].
  pose proof (nobody_heals s place one F B) as H. cbn [hurt most] in *. lia.
Qed.

Lemma everybody_keeps_the_seat : forall s before place, map at_seat (from_place s place before) = map at_seat before.
Proof. intros s before. induction before as [| one rest IH]; intros place; [reflexivity |]. cbn. rewrite IH. reflexivity. Qed.

Lemma who_falls : forall all one, NoDup (map at_seat all) -> In one all ->
  existsb (fun other => same (at_seat other) (at_seat one) && gone other) all = gone one.
Proof.
  intros all one D I. destruct (gone one) eqn:G.
  - apply existsb_exists. exists one. split; [exact I |]. rewrite G. rewrite (proj2 (same_is_equal _ _) eq_refl). reflexivity.
  - apply not_true_is_false. intros X. apply existsb_exists in X. destruct X as [other [J E]].
    apply andb_true_iff in E. destruct E as [E H]. apply same_is_equal in E.
    rewrite (one_place at_seat all other one D J I E) in H. rewrite H in G. discriminate G.
Qed.

Lemma falling_is_losing_the_last : forall s fallen, Told.flaw rs checks least many (scene s) = None -> forall before place,
  Forall (fun one => (0 <= hp one <= most one)%Z) before ->
  (forall one, In one (from_place s place before) -> fallen (at_seat one) = gone one) ->
  map (T.falls fallen) (map member before) = map member (from_place s place before).
Proof.
  intros s fallen F before. induction before as [| one rest IH]; intros place B A; [reflexivity |].
  apply Forall_cons_iff in B. destruct B as [B Rest]. cbn [map from_place]. f_equal.
  - pose proof (A (hurt s place one) (or_introl eq_refl)) as E. cbn [hurt at_seat] in E.
    unfold T.falls, member. cbn [T.who T.operators T.down hurt at_seat plays_for_the_operator]. rewrite E.
    pose proof (nobody_heals s place one F B) as H. f_equal. unfold gone in *.
    destruct (Z.leb_spec (hp one) 0) as [L | L]; [| reflexivity]. cbn [orb]. symmetry. apply Z.leb_le. lia.
  - apply IH; [exact Rest |]. intros other I. exact (A other (or_intror I)).
Qed.

(** After a round the turns call down exactly the characters that have no hit
    points left. A character's hit points and whether it is down are two
    entries of the table, and they never disagree: a character sits down with
    both from [turn_member], and no other event touches either. *)
Theorem whoever_has_no_hit_points_is_down : forall t s, NoDup (map T.who (T.party t)) -> is_of t s ->
  is_of (T.settled t (fst (comes_to s)) (snd (comes_to s))) (Sheet (afterwards s) (scene s) (taken s) (goal s) (danger s)).
Proof.
  intros t s D [P [B F]]. unfold is_of. cbn [party scene T.party T.settled]. split; [| split; [| exact F]].
  - rewrite P. apply falling_is_losing_the_last; [exact F | exact B |]. intros one I. cbn [comes_to fst].
    apply who_falls; [| exact I]. unfold afterwards. rewrite everybody_keeps_the_seat.
    rewrite P, map_map in D. exact D.
  - exact (hit_points_stay_within s F (party s) 0 B).
Qed.

(** The rules of a round are fair to the turns: when nobody is left standing,
    the campaign's end is decided. *)
Theorem a_round_is_counted_fairly : forall beside, (forall t, is_of t (beside t)) -> T.fair (fun t => comes_to (beside t)).
Proof.
  intros beside A t _ D N Down. destruct (whoever_has_no_hit_points_is_down t (beside t) D (A t)) as [P _].
  cbn [party T.party T.settled] in P. set (s := beside t) in *.
  assert (Gone : forall one, In one (afterwards s) -> gone one = true).
  { intros one I. apply (in_map member) in I. rewrite <- P in I. apply in_map_iff in I. destruct I as [m [E I]].
    pose proof (Down m I) as H. change (T.down (T.falls (fst (comes_to s)) m) = true) in H. rewrite E in H. exact H. }
  cbn [comes_to snd]. unfold R.decided.
  destruct (afterwards s) as [| one rest] eqn:E.
  - cbn [map] in P. apply map_eq_nil in P. contradiction.
  - cbn [map]. replace (forallb negb (negb (gone one) :: map (fun one => negb (gone one)) rest)) with true; [discriminate |].
    symmetry. apply forallb_forall. intros b I. change (In b (map (fun one => negb (gone one)) (one :: rest))) in I.
    apply in_map_iff in I. destruct I as [other [B I]]. subst b. rewrite (Gone other I). reflexivity.
Qed.

(** ---- A whole campaign ---- *)

(** Every table of a campaign that the scenes let open, whose hit points and
    rounds are the ruleset's, and whose lines are the turns'. [beside]: the
    sheet of a table. *)
Inductive played : T.table seat R.decision -> Prop :=
  | Opens : forall named first says beside newcomer declarer choice offered fits after,
      S.opens same most_seats (map (sitter named) first) says = None -> Forall sits_down first ->
      (forall t, is_of t (beside t)) ->
      T.read_all same same_end (T.Details newcomer declarer choice offered (fun t => comes_to (beside t)))
        (T.opened (map member first)) (T.when_measured fits [T.Asks_next]) = Some after ->
      played after
  | Goes_on : forall stand_in t a beside fits lines after, played t -> T.ended t = false ->
      (forall u, is_of u (beside u)) -> T.written same t a = T.Write lines ->
      T.read_all same same_end (T.details_of same stand_in t a (fun u => comes_to (beside u))) t
        (T.when_measured fits lines) = Some after ->
      played after.

(** The three keep a campaign going: at each table somebody can go on, until
    the campaign has ended. *)
Theorem a_campaign_goes_on_until_its_end : forall t, played t -> T.ended t = true \/ T.sound same t.
Proof.
  intros t P. apply (T.every_table_goes_on_until_its_end same same_end same_is_equal an_end_is_itself).
  induction P as [named first says beside newcomer declarer choice offered fits after O F A E
                 | stand_in t a beside fits lines after P IH O A W E].
  - apply (T.Opens same same_end (map member first)
      (T.Details newcomer declarer choice offered (fun t => comes_to (beside t))) fits after); [| | exact E].
    + exact (the_first_party_is_seated_well named first says O F).
    + exact (a_round_is_counted_fairly beside A).
  - apply (T.Goes_on same same_end stand_in t a (fun u => comes_to (beside u)) fits lines after IH O); [| exact W | exact E].
    exact (a_round_is_counted_fairly beside A).
Qed.

(** ---- Whom the host is asked for ---- *)

Lemma the_first_numbers : forall named party says,
  S.opens same most_seats (map (sitter named) party) says = None ->
  length (T.numbers (T.opened (decision := R.decision) (map member party))) <= most_seats.
Proof.
  intros named party says O.
  destruct (S.a_campaign_opens_with_what_it_needs same most_seats same_is_equal _ _ O) as [_ [L _]].
  replace (length (T.numbers (T.opened (decision := R.decision) (map member party))))
    with (S.asked_as_seats (map (sitter named) party)); [exact L |].
  unfold S.asked_as_seats, T.numbers. rewrite length_map. cbn [T.party T.opened]. generalize 1. clear.
  induction party as [| one rest IH]; intros from; [reflexivity |]. cbn [map filter T.numbered].
  change (S.for_the_operator (sitter named one)) with (plays_for_the_operator one).
  change (T.operators (member one)) with (plays_for_the_operator one).
  destruct (plays_for_the_operator one); cbn [negb]; [exact (IH from) |]. cbn [length]. rewrite (IH (S from)). reflexivity.
Qed.

Lemma the_numbers_stay : forall d lines t after, T.read_all same same_end d t lines = Some after ->
  T.numbers after = T.numbers t.
Proof.
  intros d lines. induction lines as [| one rest IH]; intros t after E; cbn [T.read_all] in E; [injection E as E; subst; reflexivity |].
  destruct (T.read same same_end t (T.event_of d t one)) as [next | why] eqn:R; [| discriminate E].
  rewrite (IH next after E). exact (T.a_seat_keeps_its_number same same_end t _ next R).
Qed.

Lemma few_enough_numbers : forall t, played t -> length (T.numbers t) <= most_seats.
Proof.
  intros t P. induction P as [named first says beside newcomer declarer choice offered fits after O F A E
                             | stand_in t a beside fits lines after P IH O A W E];
    rewrite (the_numbers_stay _ _ _ _ E); [exact (the_first_numbers named first says O) | exact IH].
Qed.

(** The add-on declares one output for each number that a seat may have, and a
    patch plugs a walk in there. So whoever is asked can be answered, from the
    first round to the last. *)
Theorem every_seat_that_is_asked_has_an_output : forall t n s, played t -> In (n, s) (T.asked_seats same t) ->
  1 <= n <= most_seats.
Proof.
  intros t n s P I. pose proof (few_enough_numbers t P) as L.
  assert (C : forall (all : list (T.member seat)) from,
    length (T.numbered from all) = length (filter (fun one => negb (T.operators one)) all)).
  { induction all as [| x all IH]; intros from; [reflexivity |]. cbn [T.numbered filter].
    destruct (T.operators x); cbn [negb]; [exact (IH from) |]. cbn [length]. rewrite (IH (S from)). reflexivity. }
  unfold T.numbers in L. rewrite length_map, C in L.
  destruct (T.each_asked_seat_has_its_own_number same t most_seats L) as [_ Within]. exact (Within n s I).
Qed.

(** ---- A scene ---- *)

(** An ability is its place in the ruleset's list: trpg_ruleset.ml, [of_json]. *)
Hypothesis by_place : R.abilities rs = map Z.of_nat (seq 0 (length (R.abilities rs))).

(** The turns take a scene without a flaw, and each number that they offer
    then is a choice that everybody at the table can roll: trpg_play.ml,
    [takes]. *)
Theorem whatever_a_scene_offers_can_be_rolled : forall offered (t : T.table seat R.decision),
  1 <= least -> Told.flaw rs checks least many offered = None -> T.ended t = false -> T.decided t = None ->
  exists after, T.read same same_end t (T.Scene_told (S (T.round t)) (length offered)) = T.Reads after /\
    T.offered after 1 = true /\
    forall number, T.offered after number = true ->
      exists one, nth_error offered (number - 1) = Some one /\
        forall has, R.seated rs has = true ->
          exists score, R.score_of has (Z.of_nat (Told.ability one)) = Some score /\
            forall dice, R.check rs dice score (Told.difficulty one) <> None.
Proof.
  intros offered t Some_choice F O D.
  destruct (S.every_choice_can_be_rolled _ _ _ _ _ _ _ F) as [[L _] All].
  unfold T.read. rewrite O, D, Nat.eqb_refl.
  replace (1 <=? length offered) with true by (symmetry; apply Nat.leb_le; lia).
  eexists. split; [reflexivity |]. unfold T.offered. cbn [T.choices]. split; [apply andb_true_iff; split; apply Nat.leb_le; lia |].
  intros number N. apply andb_true_iff in N. destruct N as [N1 N2]. apply Nat.leb_le in N1. apply Nat.leb_le in N2.
  destruct (nth_error offered (number - 1)) as [one |] eqn:E; [| apply nth_error_None in E; lia].
  destruct (All one (nth_error_In _ _ E)) as [[place P] _]. exists one. split; [reflexivity |]. intros has Seated.
  unfold Told.place in P. destruct (Nat.ltb_spec (Told.ability one) (length (R.abilities rs))) as [Listed | _]; [| discriminate P].
  unfold R.kept_assumptions in kept. injection kept as Covers _ _ _ _ _ _ _ _.
  unfold R.seated in Seated. apply andb_true_iff in Seated. destruct Seated as [Each Within].
  rewrite forallb_forall in Each, Within.
  assert (I : In (Z.of_nat (Told.ability one)) (R.abilities rs)).
  { rewrite by_place. apply in_map. apply in_seq. lia. }
  destruct (R.score_of_found has _ (Each _ I)) as [score [G J]]. exists score. split; [exact G |].
  pose proof (Within _ J) as H. apply andb_true_iff in H. destruct H as [_ H]. cbn [snd] in H.
  destruct (R.modifier_is_defined rs score Covers H) as [m M]. intros dice. unfold R.check. rewrite M. discriminate.
Qed.

End Campaign.
