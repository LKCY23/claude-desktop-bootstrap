"""Bounded, read-only local usage. Never returns transcript text or credentials."""
from collections import defaultdict
from datetime import datetime
import hashlib,json,os,stat
from pathlib import Path
from zoneinfo import ZoneInfo

COUNTERS=('input_tokens','output_tokens','cache_creation_input_tokens','cache_read_input_tokens')

def timestamp(value):
    if not isinstance(value,str):raise ValueError('timestamp_requires_string')
    result=datetime.fromisoformat(value.replace('Z','+00:00'))
    if result.tzinfo is None:raise ValueError('timestamp_requires_timezone')
    return result

def text(value):
    return isinstance(value,str) and 0<len(value)<=200 and not any(ord(c)<32 for c in value)

def inspect(sources,start,end,timezone):
    begin,finish=timestamp(start),timestamp(end);zone=ZoneInfo(timezone)
    if finish<=begin or (finish-begin).days>366:raise ValueError('invalid_usage_interval')
    messages={};ambiguous=set();issues=[];counts={'files':0,'records':0,'duplicates':0,'superseded':0};byte_count=0
    seen_files=set();source_states=[]
    for source in sources:
        root=Path(source['root']);state={'sourceRef':source['sourceRef'],'format':'claude-code-jsonl-v1','state':'ready','files':0}
        source_states.append(state)
        if root.is_symlink() or not root.is_dir():state['state']='unavailable';issues.append('source_unavailable');continue
        if root.resolve()!=root:raise ValueError('usage_root_must_be_physical')
        def walk_error(error):
            state['state']='partial';issues.append('usage_directory_unreadable')
        for folder,dirs,files in os.walk(root,followlinks=False,onerror=walk_error):
            dirs[:]=sorted(d for d in dirs if not (Path(folder)/d).is_symlink())
            for name in sorted(files):
                if not name.endswith('.jsonl'):continue
                path=Path(folder)/name
                try:
                    info=path.lstat()
                    if not stat.S_ISREG(info.st_mode) or info.st_size>16*1024*1024:raise ValueError('unsafe_usage_file')
                    identity=(info.st_dev,info.st_ino)
                    if identity in seen_files:continue
                    seen_files.add(identity);counts['files']+=1;state['files']+=1
                    if counts['files']>10000 or byte_count+info.st_size>128*1024*1024:raise ValueError('usage_scan_limit')
                    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
                    with os.fdopen(fd,'rb') as stream:
                        if (os.fstat(stream.fileno()).st_dev,os.fstat(stream.fileno()).st_ino)!=identity:raise ValueError('usage_file_changed')
                        raw=stream.read(16*1024*1024+1)
                    byte_count+=len(raw)
                    if path.stat().st_size!=info.st_size or len(raw)!=info.st_size:raise ValueError('usage_file_changed')
                    for line in raw.splitlines():
                        if not line.strip():continue
                        try:
                            if len(line)>1024*1024:raise ValueError('usage_line_limit')
                            row=json.loads(line)
                            if not isinstance(row,dict):raise ValueError('usage_schema_unknown')
                            if row.get('type')!='assistant':continue
                            message=row.get('message');usage=message.get('usage') if isinstance(message,dict) else None
                            if usage is None:continue
                            if not isinstance(usage,dict) or not all(text(x) for x in (row.get('sessionId'),message.get('id'),message.get('model'))):raise ValueError('usage_schema_unknown')
                            at=timestamp(row['timestamp'])
                            values={k:usage.get(k) for k in COUNTERS}
                            if any(v is not None and (type(v)is not int or v<0 or v>10**12) for v in values.values()) or any(values[k] is None for k in COUNTERS[:2]):raise ValueError('usage_schema_unknown')
                            key=(row['sessionId'],message['id']);item={'at':at,'model':message['model'],'usage':values,'route':row.get('routeRef') if text(row.get('routeRef')) else None}
                            old=messages.get(key);counts['records']+=1
                            if old:
                                if old==item:counts['duplicates']+=1;continue
                                if old['at']==at or old['model']!=item['model'] or old['route']!=item['route']:ambiguous.add(key);issues.append('usage_identity_conflict');continue
                                counts['superseded']+=1
                                if old['at']>at:continue
                            messages[key]=item
                        except (ValueError,TypeError,KeyError,OverflowError):issues.append('usage_record_invalid')
                except (OSError,ValueError):
                    state['state']='partial';issues.append('usage_file_unreadable')
                    if counts['files']>10000 or byte_count>=128*1024*1024:raise ValueError('usage_scan_limit')
    accepted={key:value for key,value in messages.items() if key not in ambiguous and begin<=value['at']<finish};days=defaultdict(list)
    for item in accepted.values():days[item['at'].astimezone(zone).date().isoformat()].append(item)
    def total(items):
        return {key:sum(v['usage'][key] for v in items) if items and all(v['usage'][key] is not None for v in items) else None for key in COUNTERS}
    return {'status':'partial' if issues else 'ready' if accepted else 'no-records','interval':{'from':start,'to':end,'timeZone':timezone,'endExclusive':True},'sources':source_states,'counts':counts,'sessions':len({k[0] for k in accepted}),'messages':len(accepted),'observedTotals':total(list(accepted.values())),'daily':[{'date':day,'messages':len(items),'tokens':total(items)} for day,items in sorted(days.items())],'models':sorted({v['model'] for v in accepted.values()}),'unknownHistoricalRouteMessages':sum(v['route'] is None for v in accepted.values()),'issues':dict((code,issues.count(code)) for code in sorted(set(issues))),'subscriptionPercent':None,'actualBill':None,'estimatedCost':None,'sourceSemantics':'observed local assistant usage; no billing or subscription inference; later message usage supersedes earlier snapshot','rawContentIncluded':False}
