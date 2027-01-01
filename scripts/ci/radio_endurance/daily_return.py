"""Observe station rendering with a presenter opening, a guest and a separate return."""
import json
import sys
import unittest
from pathlib import Path

version, folder = sys.argv[1:]
out = Path(folder)
sys.path.insert(0, str(Path("addons/tests").resolve()))
import test_radio_daily_studio as desk


# This query comes verbatim from 5ac10e75044635fbabb8f42b0d14e5468194552e.
before_index = "\n    SELECT s.start_seq, s.channel, s.kind, s.status, s.speaker_name, s.title, s.started_at, s.ends_at, s.station_fill, s.is_panel,\n           CASE WHEN s.status='finished' AND s.ends_at<=:cut AND s.kind='voice'\n                     AND s.duration>0 AND s.ends_at>=s.started_at+s.duration THEN s.text END words,\n           c.artist, c.title song, t.source, t.url, s.track_id, p.category,\n           CASE WHEN v.ends_at<=:cut THEN v.text END intro,\n           CASE WHEN v.ends_at<=:cut THEN v.started_at END intro_at,\n           a.turn_index, q.started_at question_at, q.ends_at question_end, q.speaker_name presenter,\n           CASE WHEN q.ends_at<=:cut THEN q.text END question,\n           -- Take the very next start on this channel before checking who spoke.\n           -- A song, interrupted line or clock correction must never be skipped.\n           CASE WHEN s.is_panel=1 AND s.start_seq>0 AND q.start_seq>0\n                     AND a.host=q.speaker AND a.guest=s.speaker AND a.thread_id=s.thread_id\n                     AND q.thread_id=s.thread_id AND q.programme_key=s.programme_key THEN (\n               SELECT CASE WHEN n.kind='voice' AND n.is_panel=0 AND n.speaker=a.host\n                                 AND n.thread_id=s.thread_id AND n.programme_key=s.programme_key\n                            THEN n.start_seq END\n                 FROM segments n WHERE n.channel=s.channel AND n.start_seq>0 AND n.start_seq>s.start_seq\n                ORDER BY n.start_seq LIMIT 1\n           ) END return_seq,\n           max(coalesce(q.ends_at, s.ends_at), coalesce(v.ends_at, s.ends_at), s.ends_at) AS complete_at,\n           json_extract(r.copy_json, '$.panel_report') report,\n           CASE WHEN s.is_panel=0 AND d.author=s.speaker AND r.submitted_at<=r.reviewed_at\n                     AND r.reviewed_at<=s.created_at AND s.created_at<=s.started_at\n                     AND json_extract(r.copy_json, '$.request_id') IS NULL\n                     AND json_type(r.copy_json, '$.panel_reply') IS NULL\n                     AND json_type(r.copy_json, '$.newsroom') IS NULL THEN r.revision END AS presenter_revision,\n           r.submitted_at, s.created_at AS queued_at,\n           notice.created_at AS review_notified_at, notice.delivered_at AS review_delivered_at,\n           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL\n                THEN json_extract(r.copy_json, '$.self_review.observation') END observation,\n           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL\n                THEN json_extract(r.copy_json, '$.self_review.change') END adjustment\n      FROM segments s\n      LEFT JOIN track_air_credits c ON c.segment_id=s.id\n      LEFT JOIN tracks t ON t.id=s.track_id\n      LEFT JOIN track_intros i ON i.track_segment_id=s.id\n      -- Earlier speech must be complete at the read. A corrected clock\n      -- can put the following start before the end of the preceding line.\n      LEFT JOIN segments v ON v.id=i.intro_segment_id AND v.channel=s.channel AND v.kind='voice'\n           AND v.status='finished' AND v.duration>0 AND v.ends_at>=v.started_at+v.duration\n           AND (CASE WHEN v.start_seq>0 AND s.start_seq>0 THEN v.start_seq<s.start_seq\n                     ELSE v.ends_at<=s.started_at END)\n      LEFT JOIN station_plays p ON p.segment_id=s.id\n      LEFT JOIN panel_asks a ON a.reply_segment_id=s.id AND a.channel=s.channel\n      LEFT JOIN segments q ON q.id=a.ask_segment_id AND q.channel=s.channel AND q.kind='voice'\n           AND q.status='finished' AND q.duration>0 AND q.ends_at>=q.started_at+q.duration\n           AND (CASE WHEN q.start_seq>0 AND s.start_seq>0 THEN q.start_seq<s.start_seq\n                     ELSE q.ends_at<=s.started_at END)\n      LEFT JOIN radio_scripts d ON d.voice_segment_id=s.id AND d.channel=s.channel\n      LEFT JOIN radio_script_versions r ON r.script_id=d.script_id AND r.revision=d.revision AND r.decision='approve'\n      -- Redispatch replaces the invitation without changing the revision.\n      -- Require one matching receipt so duplicates cannot multiply an aired line.\n      LEFT JOIN signals notice ON notice.rowid=(\n          SELECT CASE WHEN count(*)=1 THEN max(g.rowid) END FROM signals g\n           WHERE g.receipt_id=r.review_event_id AND g.receipt_id!='superseded'\n             AND g.binding='script_review' AND g.kind='radio_script_review' AND g.terminal_error IS NULL\n             AND g.coalesce_key='script:'||r.script_id AND g.created_at BETWEEN r.submitted_at AND g.delivered_at\n             AND g.delivered_at<=r.reviewed_at\n             AND CASE WHEN json_valid(g.payload_json) THEN\n                 json_extract(g.payload_json,'$.script_id')=r.script_id\n                 AND json_extract(g.payload_json,'$.revision')=r.revision\n                 AND json_extract(g.payload_json,'$.channel')=s.channel END)\n     WHERE s.started_at>=:day AND s.started_at<:end AND s.started_at<=:cut\n       AND s.status IN ('finished','playing','skipped')\n     ORDER BY s.start_seq DESC, s.started_at DESC, s.rowid DESC\n"

def lookup_times(db):
    import sqlite3, time, statistics
    stamp = 1842000000
    day = 86400
    # 500 fictitious starts a day. Only a single day's rows are in the requested edition.
    sql = """INSERT INTO segments(id,channel,kind,status,speaker,is_panel,thread_id,text,duration,
              started_at,ends_at,created_at,programme_key,start_seq)
             VALUES(?, 'main', 'voice','finished',?, ?, ?, 'test',8,?,?,?,'test',?)"""
    result = []
    count = 0
    def row(i):
        pos = i % 500
        j = pos % 12
        guest = int(j == 1 and pos < 480)
        t = stamp + i//500*day + pos*60
        return ("voice"+str(i), "g" if guest else "h", guest, "t"+str(i-j) if pos < 480 else None,
                t, t+8, t-1, i+100)
    for days in (30,180,365):
        end = days * 500
        db.execute("BEGIN")
        db.executemany(sql,(row(i)for i in range(count,end)))
        db.executemany("""INSERT INTO panel_asks(id,thread_id,host,guest,prompt,ask_segment_id,
                        reply_segment_id,state,created_at,updated_at)
                        VALUES(?,?,'h','g','private',?,?,'answered',?,?)""",
           (("ask"+str(i),"t"+str(i),"voice"+str(i),"voice"+str(i+1),row(i)[4],row(i)[4]+65)
            for i in range(count,end)if i%500<480 and i%500%12==0))
        db.execute("COMMIT")
        count = end
        bounds = dict(day=stamp+(days-1)*day,end=stamp+days*day,cut=stamp+days*day)
        def time_query(query):
            times = []
            for _ in range(3):
                start = time.perf_counter()
                rows = tuple(db.execute(query,bounds))
                times.append(round(1000*(time.perf_counter()-start),3))
            plan = [str(r[3]) for r in db.execute("EXPLAIN QUERY PLAN "+query,bounds)
                    if "SEARCH n " in r[3] or "TEMP B-TREE" in r[3]]
            keys=[(r["start_seq"],r["return_seq"])for r in rows if r["return_seq"]]
            return dict(ms=times,median=statistics.median(times),plan=plan),keys
        old, a = time_query(before_index)
        curr, b = time_query(desk.daily_studio._AIR)
        assert a == b and len(b)==40 and all(r == k+1 for k,r in b)
        measured=dict(days=days,starts=count,identical=len(b),earlier=old,current=curr,sqlite=sqlite3.sqlite_version)
        print("Station clock",json.dumps(measured),flush=True)
        result.append(measured)
    (out/"read-times.json").write_text(json.dumps(result,indent=2))


class Guest(desk.DailyTests):
    async def runTest(self):
        self.enable()
        air = self.air
        first = await air.speak(actor="host-a", channel="main", consent=True, delivery=desk.Delivery.AD_LIB,
            text="저는 첫차 타는 사람이 제일 부지런한 줄 알았어요.", ask_guest="guest-c")
        invite = first["panel_ask"]
        thread = invite["thread_id"]
        reply = await air.panel_reply(actor="guest-c", ask_id=invite["ask_id"], decision="accept",
            text="첫차가 출발할 때 차고지에서 퇴근하는 사람도 있어요.", consent=True)
        self.clock.advance(8)
        await air.tick()
        guest = reply["segment"]["id"]
        self.assertEqual(self.store.current_segment()["id"],guest)
        words = "그럼 저는 반대편을 보고 있었네요. 오늘 첫 인사는 막 일을 마친 분들께 드릴게요."
        draft = await air.speak(actor="host-a",channel="main",thread_id=thread,no_reply=True,
                                delivery=desk.Delivery.SCRIPTED,consent=True,text=words)
        script = draft["script_id"]
        event = air.scripts._get(script)["review_event_id"]
        self.store.mark_signal_delivered(draft["delivery"]["delivery_id"], event, self.clock())
        self.clock.advance(8)
        await air.tick()
        self.assertEqual(self.store.get_segment(guest)['status'],'finished')
        self.clock.advance(7.404)
        await air.scripts.review("news-ed", script, 1, desk.Verdict.APPROVE, None, None, event, lambda: None)
        self.clock.advance(.031)
        await air.tick()
        current = self.store.current_segment()
        self.assertEqual(current["text"],words)
        captures = []
        for phase in ("playing","finished"):
            if phase=="finished":
                self.clock.advance(8)
                await air.tick()
            await self.refresh()
            html = (self.output/"index.html").read_bytes()
            (out/(version+"-"+phase+".html")).write_bytes(html)
            rows = self.csv("dialogue")
            self.assertEqual(len(rows),2)
            self.assertNotIn(event,str(rows))
            self.assertNotIn(thread,str(rows))
            self.assertEqual(words in rows[1],version=="change" and phase=="finished")
            if version=="change":
                self.assertEqual(rows[1][-2:],["7.404","7.404"] if phase=="finished" else ["",""])
            captures.append(dict(phase=phase,dialogue=rows,spoken_count=len(self.csv("spoken"))-1))
        (out/(version+".json")).write_text(json.dumps(captures,indent=2,ensure_ascii=False))
        (out/(version+"-desk.zip")).write_bytes((self.output/(self.day+".zip")).read_bytes())
        if version=="change":
            lookup_times(self.store.db)
        print(version,"rows",[(v["phase"],len(v["dialogue"][1]),v["spoken_count"])for v in captures],flush=True)


result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Guest("runTest")]))
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
