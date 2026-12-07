### Fixed

- Provider: the OpenAI Responses stream decoder reads a usage object without `input_tokens_details`, or with it null, as having no cache-write breakdown instead of failing the terminal frame with "Can't get member 'cache_write_tokens_details' of non-object type null" (#PRNUM).
