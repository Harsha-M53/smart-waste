"""
Smart Bin Simulator - pushes FAKE fill-level readings to the cloud, only when YOU ask.

Nothing runs in a loop. Every command sends readings once and returns.

    python simulator.py status                 # show all bins
    python simulator.py set 3 72               # bin 3 -> 72%
    python simulator.py demo 3                 # 45 -> 72 -> 88 on bin 3, one step per Enter
    python simulator.py demo 3 --steps 45,72,88
    python simulator.py nudge                  # random small change on every bin (makes the grid look alive)
    python simulator.py empty-reading 3        # a ~2% reading (verifies a "Mark Emptied" click)

Setup: pip install supabase python-dotenv   (then copy .env.example to .env and fill it in)
"""
import argparse
import os
import random
import sys

from dotenv import load_dotenv
from supabase import create_client

load_dotenv()
URL = os.getenv("SUPABASE_URL")
KEY = os.getenv("SUPABASE_SERVICE_KEY")  # service role key: stays on THIS laptop, never in the website
if not URL or not KEY:
    sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY. Copy .env.example to .env and fill it in.")

db = create_client(URL, KEY)


def push(bin_id: int, fill: int) -> None:
    """One reading = one row. The database trigger does everything else (status, alert, verify)."""
    fill = max(0, min(100, int(fill)))
    db.table("readings").insert({"bin_id": bin_id, "fill_percent": fill}).execute()
    print(f"  -> Bin {bin_id:>2}: {fill}%")


def status() -> None:
    rows = db.table("bins").select("id,label,location,fill_percent,status").order("id").execute().data
    for b in rows:
        print(f"  {b['id']:>2}  {b['label']:<8} {b['fill_percent']:>3}%  {b['status']:<9} {b['location']}")


def demo(bin_id: int, steps: list[int]) -> None:
    print(f"Demo on bin {bin_id}: {' -> '.join(f'{s}%' for s in steps)}")
    for s in steps:
        input(f"Press Enter to send {s}% ... ")
        push(bin_id, s)
    print("Done.")


def nudge() -> None:
    rows = db.table("bins").select("id,fill_percent").order("id").execute().data
    for b in rows:
        push(b["id"], b["fill_percent"] + random.randint(-3, 8))


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    s = sub.add_parser("set"); s.add_argument("bin", type=int); s.add_argument("percent", type=int)
    d = sub.add_parser("demo"); d.add_argument("bin", type=int); d.add_argument("--steps", default="45,72,88")
    sub.add_parser("nudge")
    e = sub.add_parser("empty-reading"); e.add_argument("bin", type=int)
    a = p.parse_args()

    if a.cmd == "status":
        status()
    elif a.cmd == "set":
        push(a.bin, a.percent)
    elif a.cmd == "demo":
        demo(a.bin, [int(x) for x in a.steps.split(",")])
    elif a.cmd == "nudge":
        nudge()
    elif a.cmd == "empty-reading":
        push(a.bin, random.randint(0, 4))


if __name__ == "__main__":
    main()
