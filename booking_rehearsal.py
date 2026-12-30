"""Read-only checks for an operator-led coaching rehearsal on two fresh local simulators.
The only writes to the emulator come from the app. This helper signs in, queries and reads.
"""
from dataclasses import dataclass
import getpass
import re
import sys
import time
from connected_rehearsal import DB, actors, local, require

STAGE = "coaching setup"


def query(user, collection, key, value):
    query_body = {"from": [{"collectionId": collection}], "limit": 8, "where": {"fieldFilter": {
        "field": {"fieldPath": key}, "op": "EQUAL", "value": value}}}
    response = local(8080, DB[:-1]+":runQuery", user[1], {"structuredQuery": query_body})
    require(isinstance(response, list) and response)
    return [item["document"] for item in response if "document" in item]


def document(actor, path):
    return local(8080, DB+path, actor[1])


def denied(actor, path):
    require(local(8080, DB+path, actor[1], denied=True) is None)


def same(record, other):
    require(record["name"] == other["name"] and record["updateTime"] == other["updateTime"]
            and record["fields"] == other["fields"])


def fields_match(doc, **entries):
    for key, expected in entries.items():
        value = doc["fields"][key]
        if isinstance(expected, bool):
            require(value["booleanValue"] is expected)
        elif isinstance(expected, int):
            require(int(value["integerValue"]) == expected)
        else:
            require(value["stringValue"] == expected)


@dataclass(frozen=True)
class Rehearsal:
    player: tuple
    coach: tuple
    outsider: tuple
    times: tuple

    @classmethod
    def open(cls):
        player, coach, outsider = actors(("player","coach","teammate"))
        listing = "coachDirectory/" + coach[0]
        fields_match(document(player, listing), displayName="Dune Coach", game="VALORANT",
                     published=True, hourlyFils=6000)
        payload = {"structuredQuery": {"from": [{"collectionId":"openings"}], "limit": 4,
                   "where": {"fieldFilter": {"field": {"fieldPath":"available"}, "op":"EQUAL",
                                              "value": {"booleanValue":True}}}}}
        openings = local(8080, DB+listing+":runQuery", player[1], payload)
        times = []
        for row in openings:
            slot = row["document"]
            fields_match(slot, available=True, minutes=30)
            start = int(slot["fields"]["startEpoch"]["integerValue"])
            require(start > time.time() and slot["name"].endswith("/"+listing+"/openings/"+str(start)))
            times.append(start)
        require(len(set(times)) == len(times) == 3)
        scenario = cls(player, coach, outsider, tuple(sorted(times)))
        require(not scenario.bookings(player, "playerUID") and not scenario.bookings(coach, "coachUID"))
        require(not scenario.messages(player, "senderUID") and not scenario.messages(coach, "recipientUID"))
        scenario.calendars(None)
        return scenario

    @staticmethod
    def bookings(actor, field):
        return query(actor, "bookings", field, {"stringValue":actor[0]})

    @staticmethod
    def messages(actor, field):
        return query(actor, "directMessages", field, {"stringValue":actor[0]})

    def calendars(self, start):
        # Read each participant's own quarter-hour markers. A booking row or
        # a withdrawn public opening alone is insufficient calendar proof.
        require(start is None or start in self.times)
        reserved = set() if start is None else {start, start+900}
        quarters = {instant+offset for instant in self.times for offset in (0,900)}
        for actor in (self.player, self.coach):
            found = set()
            for epoch in sorted(quarters):
                path = "coachDirectory/"+actor[0]+"/occupied/"+str(epoch)
                row = local(8080, DB+path, actor[1], missing=True)
                if row is None:
                    continue
                require(row["name"].endswith("/"+path) and set(row["fields"])=={"busy"})
                fields_match(row,busy=True)
                found.add(epoch)
            require(found == reserved)

    def receipt(self, stage, previous=None):
        require(stage in ("requested","confirmed","pending","accepted"))
        a, b, other = self.player, self.coach, self.outsider
        left, right = self.bookings(a, "playerUID"), self.bookings(b, "coachUID")
        require(len(left)==len(right)==1)
        row, = left
        same(row, right[0])
        key = row["name"].split("/")[-1]
        require(re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}",key) and row["name"].endswith("/bookings/"+key))
        fields = row["fields"]
        if previous is not None:
            require(previous["name"]==row["name"] and previous["updateTime"]!=row["updateTime"]
                    and previous["fields"]["createdAt"]==fields["createdAt"])
        start = self.times[1 if stage=="accepted" else 0]
        fields_match(row,requestID=key,playerUID=a[0],coachUID=b[0],startEpoch=start,slotID=str(start),
                     status="requested" if stage=="requested" else "confirmed",
                     minutes=30,hourlyFils=6000,priceFils=3000)
        require(fields["focus"]["stringValue"].strip())
        require("previousStart" not in fields and "previousMinutes" not in fields)
        if stage in ("pending","accepted"):
            fields_match(row,proposalState=stage,proposedStart=self.times[1],proposedMinutes=30)
            require("proposedAt" in fields)
            require(8 <= len(fields.get("proposalReason",{}).get("stringValue","").strip()) <= 300)
            if stage=="accepted":
                require("movedAt" in fields)
        else:
            require("proposalState" not in fields)
        denied(other,"bookings/"+key)
        self.calendars(start)
        for instant in self.times:
            slot = document(a,"coachDirectory/"+b[0]+"/openings/"+str(instant))
            fields_match(slot,startEpoch=instant,minutes=30,available=instant!=start)
        return row

    def native_receipt(self,stage,previous=None):
        require(stage in ("requested","confirmed") and (stage=="requested")== (previous is None))
        if previous is not None:
            fields_match(previous,status="requested",focus="Retake timing")
        booking = self.receipt(stage,previous)
        fields_match(booking,focus="Retake timing")
        # Opening a conversation in this journey must never send a message.
        require(not self.messages(self.player,"senderUID") and not self.messages(self.coach,"recipientUID"))
        return booking

    def plan(self, receipt):
        key = receipt["name"].split("/")[-1]
        path = "bookings/"+key+"/practicePlans/assigned"
        row = document(self.player,path)
        same(row,document(self.coach,path))
        fields_match(row,title="Retake timing",game="VALORANT")
        fields = row["fields"]
        steps = fields["steps"]["arrayValue"]["values"]
        require(len(steps)==3 and all(step["stringValue"].strip() for step in steps))
        require(all(fields[name]["stringValue"].strip() for name in ("objective","debrief")))
        denied(self.outsider,path)

    def message(self, read, sent=None):
        left = self.messages(self.player, "senderUID")
        right = self.messages(self.coach, "recipientUID")
        require(len(left)==len(right)==1)
        row, = left
        same(row, right[0])
        key = row["name"].split("/")[-1]
        require(re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}",key) and row["name"].endswith("/directMessages/"+key))
        fields_match(row,senderUID=self.player[0],recipientUID=self.coach[0])
        fields = row["fields"]
        require(fields["body"]["stringValue"].strip() and fields["sentAt"]["timestampValue"])
        if read:
            require(sent is not None and sent["name"]==row["name"] and sent["updateTime"]!=row["updateTime"])
            require(fields["readAt"]["timestampValue"] and sent["fields"]=={k:v for k,v in fields.items() if k!="readAt"})
        else:
            require("readAt" not in fields)
        denied(self.outsider,"directMessages/"+key)
        return row


def observe(instructions):
    global STAGE
    STAGE = instructions
    print("\n" + STAGE)
    require(getpass.getpass("After observing it, enter OK (hidden). Anything else stops. ").strip()=="OK")


def main():
    check = Rehearsal.open()
    print("Verified separate player, coach and unrelated user. Three future openings. No existing bookings or messages.")
    if sys.argv[1:] == ["--check-fixtures"]:
        print("Fixture check only. Native steps pending.")
        return
    require(not sys.argv[1:] and sys.stdin.isatty())
    print("Use player on iPhone and coach on iPad. No personal details. No payment is taken.")
    observe("On iPhone open Coaches → Dune Coach → first opening. Enter a fictional focus. Review booking → Send booking request. On iPad open Studio → Coach dashboard. Check the pending request and BD 3.000 sample price on both.")
    request = check.receipt("requested")
    observe("iPad → Accept request → Confirm session. On iPhone check My sessions now shows Confirmed for that time. Use Refresh if needed.")
    original = check.receipt("confirmed", request)
    observe("iPad → Propose a new time → earliest other opening → explain the change in 8–300 characters → Review new time → Send proposed time. On the phone check both the original and proposed times. Do not accept yet.")
    offer = check.receipt("pending", original)
    observe("iPhone → Accept new time → Confirm move. Check both calendars. If asked, finish releasing the old time. Verify the new time and a single confirmed booking on each.")
    saved = check.receipt("accepted", offer)
    observe("iPad → Details and practice plan → Attach practice plan → Practice library → Retake timing → Use as template → Save. Go back twice to Choose a plan and select Retake timing. Open Details and practice plan on iPhone and check all three steps. Close both details.")
    check.plan(saved)
    observe("iPhone → Message coach. Send a short fictional message once. Keep iPad in Studio without opening Inbox.")
    sent = check.message(False)
    observe("iPad → Message player. Keep the message visible until the phone shows Read. Check there is one copy.")
    check.message(True,sent)
    print("Verified a single booking and price, player-approved move, restored availability, private plan, unread-to-read message and outsider denials. Visual steps were operator observations.")


if __name__=="__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt):
        sys.exit("Stopped or check failed during "+STAGE+". No credentials or records logged.")
