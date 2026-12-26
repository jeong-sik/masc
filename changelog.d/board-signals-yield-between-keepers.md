### Performance

- Routing a Board post yields after each Keeper instead of holding the main domain for the whole fleet, the volume check reads the host's volume names once per sweep, and the librarian's prompt is rendered and hashed on a worker.
