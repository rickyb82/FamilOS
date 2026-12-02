"""Read-only episode selection preserves source revisions and real naps."""
from copy import deepcopy
import json
import time

from app.services.homepulse.sleep import coalesce_periods, select_sleep_periods
from app.services.homepulse.store import HomePulseStore


def period(identity, start, duration, source='oura-ecore', complete=True):
    return dict(id=identity, started_at=start, ended_at=start+duration,
                time_in_bed_seconds=duration, source=source,
                total_sleep_seconds=duration-60 if complete else None,
                stage_seconds={'awake':60, 'rem':0, 'light':duration-60, 'deep':0} if complete else None,
                phases_30_seconds='234' if complete else None,
                phases_5_minutes=None)


def test_anonymized_observed_revision_geometry_yields_four_existing_analyses():
    # Relative offsets/durations only, from a minimized status report. No real
    # acquisition timestamps, identifiers, native records or health values.
    geometry = [(521603,25320,True),(521561,17400,True),(521559,16500,True),
                (521557,15600,True),(521551,25371,False),(432185,29280,True),
                (432181,8094,False),(432151,29313,False),(92112,23160,True),(0,24600,True)]
    rows=[period(str(i),start,duration,'oura-ecore' if full else 'oura-ring-bedtime',full)
          for i,(start,duration,full) in enumerate(geometry)]
    before=deepcopy(rows)
    selected=select_sleep_periods(rows)
    assert [row['id'] for row in selected]==['0','5','8','9']
    assert rows==before
    assert all(any(row is original for original in rows) for row in selected)


def test_complete_analysis_precedes_longer_empty_and_partial_windows():
    full=period('full',100,1000)
    empty=period('empty',0,2000,'oura-ring-bedtime',False)
    partial=period('partial',50,1500,complete=False)
    partial['phases_30_seconds']='23'
    assert select_sleep_periods([empty,partial,full])==[full]
    assert full['started_at']==100 and full['ended_at']==1100
    assert full['phases_30_seconds']=='234'


def test_summary_completeness_precedes_partial_phase_only_projection():
    full=period('full',100,1000);full['phases_30_seconds']=None
    partial=period('partial',100,1000,complete=False)
    partial['phases_30_seconds']='23';partial['phases_5_minutes']='23'
    assert select_sleep_periods([partial,full])==[full]


def test_empty_input_and_inclusive_endpoint_overlap():
    assert select_sleep_periods([])==[]
    left=period('left',0,100);touching=period('touching',100,200)
    assert select_sleep_periods([left,touching])==[touching]
    separate={**touching,'started_at':101,'ended_at':301}
    assert select_sleep_periods([left,separate])==[separate,left]


def test_disjoint_same_day_nap_and_distinct_nights_remain():
    rows=[period('night',0,100),period('nap',200,100),period('next-night',86400,100)]
    assert [row['id'] for row in select_sleep_periods(rows)]==['next-night','nap','night']


def test_overlapping_chain_is_not_collapsed_as_connected_component():
    rows=[period('left',0,100),period('bridge',90,20),period('right',105,100)]
    assert [row['id'] for row in select_sleep_periods(rows)]==['right','left']


def test_ties_and_arrival_order_select_same_existing_row():
    left=period('a',0,100);right=period('b',10,100)
    assert select_sleep_periods([left,right])==[right]
    assert select_sleep_periods([right,left])==[right]
    identical={**left,'id':'z'}
    assert select_sleep_periods([left,identical])==[identical]
    assert select_sleep_periods([identical,left])==[identical]
    # Firmware-only windows still use longest-interval selection.
    empty=[period('small',0,100,'oura-ring-bedtime',False),
           period('large',10,200,'oura-ring-bedtime',False)]
    assert select_sleep_periods(empty)==[empty[1]]


def test_publication_cleanup_retains_its_strict_endpoint_contract():
    full=period('full',100,1000)
    revised=period('revision',110,1200)
    assert len(coalesce_periods([full,revised]))==2
    assert select_sleep_periods([full,revised])==[revised]


def test_store_selection_is_owner_private_and_does_not_change_saved_rows(tmp_path):
    store=HomePulseStore(tmp_path/'private');start=int(time.time())-7200
    rows=[period('full',start,3600),period('partial',start+40,1800),
          period('empty',start-40,3700,'oura-ring-bedtime',False)]
    other=period('other-owner',start-10,4000)
    with store.connection(True) as db:
        for owner,row in [('a',row) for row in rows]+[('b',other)]:
            db.execute('INSERT INTO sleep_periods VALUES(?,?,?,?,?,?,?)',
                       (owner,row['started_at'],row['ended_at'],row['id'],json.dumps(row),'synthetic',time.time()))
        db.execute("INSERT INTO history(owner_id,ring_id,raw_hex,digest,tag,cursor,received_at) VALUES('a','synthetic','410401000000','synthetic-raw',65,1,?)",(time.time(),))
        # Preserve the run payload byte-for-byte; selection never opens it.
        db.execute('INSERT INTO native_runs(owner_id,source_input_sha256,result,result_sha256,created_at) VALUES(?,?,?,?,?)',
                   ('a','synthetic-input','{"synthetic":true}','synthetic-result',time.time()))
    with store.connection() as db:
        before={table:db.execute(f'SELECT * FROM {table} ORDER BY rowid').fetchall()
                for table in ('sleep_periods','history','native_runs')}
    assert [row['id'] for row in store.sleep('a')['periods']]==['full']
    assert [row['id'] for row in store.sleep('b')['periods']]==['other-owner']
    assert [row['id'] for row in store.sleep('a')['periods']]==['full']
    with store.connection() as db:
        for table,saved in before.items():
            assert [tuple(row) for row in db.execute(f'SELECT * FROM {table} ORDER BY rowid')]==[tuple(row) for row in saved]
