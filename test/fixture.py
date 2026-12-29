"""Synthetic data for screenshots and tests only. Never installed."""
from datetime import datetime, timedelta
import json
from pathlib import Path
import sqlite3
import subprocess

SQL = """SELECT id, customer, status, total, region, placed_at, details
FROM orders
WHERE total >= 0
ORDER BY id DESC;"""


def seed(home):
    path = Path(home)/'sample.sqlite'
    db = sqlite3.connect(path)
    db.executescript("""
        CREATE TABLE orders(id INTEGER PRIMARY KEY,customer TEXT,status TEXT,
          total REAL,region TEXT,placed_at DATETIME,details JSON);
        CREATE VIEW customers AS SELECT customer, region, count(*) AS orders,
          round(sum(total),2) AS spend FROM orders GROUP BY customer,region;
        CREATE VIEW daily_sales AS SELECT date(placed_at) AS day,
          count(*) AS orders,round(sum(total),2) AS revenue FROM orders GROUP BY day;
    """)
    names = ['Leila Hassan','Jin Park','Sofia Costa','Ada Brooks','Eli Martin','Noah Chen',
             'Mia Wilson','Aarav Shah','Kai Tanaka','Chloé Laurent','Jonas Weber','Priya Rao']
    regions = 'London Seoul Lisbon Austin Berlin Singapore Toronto Kathmandu Tokyo Paris Frankfurt Mumbai'.split()
    for i in range(360):
        details = None if i%5 == 2 else json.dumps(
            dict(channel='web' if i%3 else 'mobile', items=i%6+1),separators=(',',':'))
        db.execute('INSERT INTO orders VALUES (?,?,?,?,?,?,?)',
                   (10842-i,names[i%12],['Paid','Pending','Paid','Refunded','Paid','Paid','Pending'][i%7],
                    ((i*11971+14250)%98000)/100,regions[i%12],
                    datetime(2026,10,18,13,42)-timedelta(seconds=5321*i),details))
    db.commit()
    db.close()
    def cli(*args):
        return subprocess.check_output(['./graze',*args])
    cli('connect','sample','sqlite:'+str(path))
    cli('save','recent_orders',SQL)
    cli('save','sales_by_day','SELECT * FROM daily_sales ORDER BY day DESC')
    cli('run','sample','recent_orders')
