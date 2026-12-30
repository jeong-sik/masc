"""Record live events in a fresh isolated accessibility session."""
import pyatspi,time,json
def event(e):
    try:
        data=str(e.any_data)
        if e.source.getRoleName() in ("status bar","alert") or any(k in data for k in ("dBFS","입력","below")):
            print(json.dumps(dict(at=time.time(),kind=e.type,role=e.source.getRoleName(),
                 app=e.source.getApplication().name,info=data[:260]),ensure_ascii=False),flush=True)
    except Exception:
        pass
pyatspi.Registry.registerEventListener(event,"object:announcement","object:text-changed:insert","object:text-changed:delete","object:children-changed:add","object:children-changed:remove")
pyatspi.Registry.start()
