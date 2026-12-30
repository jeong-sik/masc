type source = Mach_task_info | Proc_statm
type sample = { resident_bytes : int64; source : source }

external resident_set : unit -> (sample, string) result = "masc_process_resident_set"

type footprint = { charged_bytes : int64; peak_bytes : int64 }

external footprint : unit -> (footprint option, string) result = "masc_process_footprint"
