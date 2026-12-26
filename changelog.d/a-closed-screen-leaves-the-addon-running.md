### Fixed

- Closing a dashboard screen while it waits for a Lane Add-on no longer stops that Add-on for everybody. It happened over HTTP/2, which a browser uses on the HTTPS port. The call now runs to its end, and only the answer is dropped.
