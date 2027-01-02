# sangokushi-3 — Reading the realm

Part of the `sangokushi-3` Skill. Same caveat as the main file: these are observations
from a real campaign state; apply them only when the visible prompt matches.

Observed on 2026-12-30 in a 손소 campaign, 241년 3월, on a private copy of the
running machine. The four screens below took 14 calls, closing them included. They
spend no officer's order and show where the campaign can grow. They fit the first
command prompt of a year and the prompt before an expedition.

What the Keeper recorded on the shared machine, and was not tried again on the copy,
is marked "Keeper's record" below.

## Four screens

Each row starts at the command prompt `<군주>님, <번호>.<도시>에 명령을(0-9)?`.

| Screen | `keys`, one list per call | What to count |
| --- | --- | --- |
| 세력지도 | `["4","enter"]`, `["6","enter"]`, then `masc_machine_step` | cities of each colour; white is a city without a ruler |
| 속령일람 | `["4","enter"]`, `["4","enter"]`, then `["0"]` | first page: people, gold, food; after `0`: soldiers and officers. `*` is a delegated city |
| 이동 | `["1","enter"]`, `["1","enter"]` | arrows: where an officer of this city can go, empty cities included |
| 전쟁 | `["1","enter"]`, `["4","enter"]` | arrows: which enemy cities this one can attack |

The call that opens 세력지도 came back black with `settled: false`; one
`masc_machine_step` drew the map. Any key closes it. At each of the other three, one
empty `enter` led straight back to the command prompt.

The small squares beside the city numbers on the ordinary map have the same colours
as 세력지도, so a white square is visible at every command prompt.

In that month the four screens said: 6 cities, 10 officers and 118,474 soldiers of
ours; 31, 44 and 45 white; four of the six cities delegated with one officer each.

## An empty city

`["4","enter"]`, `["3","enter"]`, `["3","1","enter"]`, `["3","enter"]` opened
31.영릉: `미통치상태`, 0 soldiers, 2,184,200 people. None of our six cities had as
many. 44.건녕 was empty as well, with 29,063 gold and 478,767 food. An earlier note
from this campaign says that 44 and 45 connect only through 41.성도.

An officer who moves into an empty city takes it, with no battle. A city can also
become empty: 46.남해 did when 송겸, its 태수, died, and 28.무릉 did when its last
officer left (below).

27.강릉 and 26.강하 had no arrow to 31, and 28.무릉, which borders it, was delegated
and asked for no orders. Moving the ruler solved both, inside one month:

1. At 27.강릉: `1` (군사), `1` (이동), `28`, officer `1` (손소, the ruler), an empty
   `enter` to end the list, an empty `enter` at each amount, `y`.
2. The next command prompt was 28.무릉, in the same month and no longer delegated.
   Its other officer, 손낭, could still take an order.
3. At 28.무릉: `1`, `1`, `31`, officer `2` (손낭), an empty `enter`, 1000 gold, 10000
   food, `y`. 속령일람 then listed 31.영릉 with 손낭 and his 15,500 soldiers: 7 cities.

The amounts asked depend on what the city holds. 27.강릉 asked seven, from gold to
몽충. 28.무릉 had no weapons and asked two, gold and food; `이동하겠습니까(Y/N)?` came
next. An empty `enter` there answers no and drops the move without a message: on the
shared machine three calls with five to seven `enter` in a row lost it that way, and
one `enter` per call reached the `y`.

A city whose last officer leaves has no ruler any more. On the shared machine 손낭 left
28 in 3월 and the ruler left it in 4월; in 5월 속령일람 had no 28 and its square on the map
was white. Second page of 속령일람, before the `y`: does another officer stay?

29.장사 showed an arrow to 31 too. The price was on the same page: 27.강릉, which
borders the enemy city 24, was left with one officer and 7,572 soldiers, delegated.

## Delegated cities

The city where the ruler stands takes direct orders, from the moment he arrives. The
city he leaves became delegated when only 손유 stayed there.

Keeper's record, 30.계양 in 236년: 손익, a 무관, was appointed 태수 again and the `*`
stayed. 능통, a 장군, was appointed there in 12월; the `*` was gone and 계양 asked for
orders the same month. One city, one officer of each rank: look at the `*` after an
appointment.

`2` (인사) → `5` (위임) → `3` (도시단위) only changes the kind of delegation.

## An enemy city and its neighbours

At `어느 곳의 정보를 보겠습니까(1-46)?` only our cities and the empty ones had
arrows. 23, 24, 25, 37 and 42 were refused without a message. `4` → `1` (밀정) showed
arrows on the enemy cities, and takes one officer away for the months he is sent.

A spy did not always bring the number of soldiers. Keeper's record: at 29.장사 in 236년
11월 it was 27,100, with the officers it belonged to; at 24.양양 in 240년 7월 the list of
officers opened and the soldiers did not show. Before the attack, look at which of the
two the city's page shows.

A siege is fought against the neighbours as well. Keeper's record of two:

| Attack | Defenders at the start | After help arrived |
| --- | --- | --- |
| 29.장사, 236년 | 27,100 | 75,900 on day 3 |
| 24.양양, 240년 8월 | 28,386 | 90,156 on day 2, from 25 alone |

Our army at 24 was 37,705 men, more than the defenders at the start. Before an
expedition, 세력지도 shows how many cities of the target's colour touch it. Here help
came to 48,800 soldiers the first time and to about 62,000 from one city the second.

## What to keep

Five lines are enough to compare one year with the next: our cities, officers and
soldiers; the empty cities and the road to each; the enemy cities that touch us; the
one target of this year; what would call the attack off. Keep them as one note and
rewrite it, so that the newest reading is the one a later turn finds.
