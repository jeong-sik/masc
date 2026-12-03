type call = private { id : string; request : string; key : string }
type scope = { origin : string; authority : string; account : string }
val prepare : dir:string -> scope -> request:string -> (call, string) result
val record_terminal : dir:string -> call -> digest:string -> evidence:string -> (unit, string) result
val forget : dir:string -> call -> (unit, string) result
val pending : dir:string -> scope -> ((call * string) list, string) result
