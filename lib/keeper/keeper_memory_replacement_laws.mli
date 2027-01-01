
type 'k change =
| Keep
| Removed
| Move of 'k
| Invalid

type 'k event =
| Anchor of 'k * 'k
| Inspect of ('k -> 'k change)

type 'k path =
| Waiting
| Following of 'k * 'k list
| Ended of 'k * 'k list
| Conflict

val advance : ('a1 -> 'a1 -> bool) -> 'a1 path -> 'a1 event -> 'a1 path
