"""Compare the 200 public acceptance cases by Space behavior and optional suggestions."""
import argparse
import csv
import hashlib
import json
import math
import statistics
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODELS = {"pg200": "PG200", "nova-only": "Nova", "nova": "Nova + PG200", "typesafe": "TypeSafe Jev",
          "rimewhale-tev-q8": "rimewhale-tev-q8:0.8b", "qwen3.8": "qwen3.8:latest", "gemma4": "gemma4:31b",
          "qwen3.6": "qwen3.6:35b", "muse-glimmer": "muse-glimmer:30b-mlx", "qwen4": "qwen4:35b-a3b-dflash2-nvfp4"}


def load(folder, name):
    return list(map(json.loads, (folder / (name + '.jsonl')).read_text().splitlines()))


def trial(name, row, baseline):
    if row['id'] != baseline['id'] or row.get('base',baseline['base']) != baseline['base']:
        raise ValueError('case or baseline mismatch')
    if row.get('candidates', baseline['candidates'])[:16] != baseline['candidates'][:16]:
        raise ValueError('candidate order mismatch')
    asked = len(baseline['candidates']) > 1 and bool(baseline['model_context'])
    if asked != ('model_ms' in row):
        raise ValueError('incomplete timing')
    base = baseline['base']
    first = row.get('promoted', base)
    # For a pair, use its promoted leader before any secondary Tab alternative.
    pick = row.get('promoted',row.get('suggestion',base))
    if 'displayed_pair' in row and first != row['displayed_pair'][0]:
        raise ValueError('displayed top mismatch')
    if name == 'typesafe':
        eligible = row.get('suggestion') in baseline['auto_first_eligible']
        qualifies = eligible and 0.9 <= row.get('confidence',0) <= 1 and 0.9 <= row.get('probability',0) <= 1
        if qualifies != ('promoted' in row):
            raise ValueError('Jev promotion gate mismatch')
    if name not in ('pg200','nova','nova-only','typesafe') and first != base:
        raise ValueError('unexpected automatic Ollama promotion')
    if row.get('model_unavailable') and (first != base or pick != base):
        raise ValueError('invalid failure fallback')
    if pick not in row.get('candidates',baseline['candidates']):
        raise ValueError('not a valid candidate')
    status = ('skip' if not asked else 'error' if row.get('model_unavailable') else
              'abstain' if row.get('abstained') else 'response')
    return dict(model=MODELS[name], **{k:baseline[k] for k in ['id','scoring','context','pinyin','target','base']},
                first=first, pick=pick, status=status, ms=round(row['model_ms'],3) if asked else '',
                confidence=row.get('confidence',''),probability=row.get('probability',''))


def summarize(rows):
    scored = [r for r in rows if r['scoring']=='accuracy']
    assert len(scored)==169 and len(rows)==200 and len({r['id'] for r in rows})==200
    def grade(key):
        hits = sum(r[key]==r['target'] for r in scored)
        fixed = sum(r[key]==r['target']!=r['base'] for r in scored)
        wrong = sum(r[key]!=r['target']==r['base'] for r in scored)
        assert hits==52+fixed-wrong
        return hits,fixed,wrong
    times = sorted(r['ms'] for r in rows if r['status'] in ('response','abstain'))
    states = Counter(r['status'] for r in rows)
    assert states['skip']==5
    return dict(space=grade('first'),pick=grade('pick'),errors=states['error'],returned=len(times),
                p50=round(statistics.median(times),1) if times else None,
                p95=round(times[math.ceil(len(times)*.95)-1],1) if times else None,
                control=sum(r['first']==r['base'] for r in rows if r['scoring']=='retain_order_control'))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory',type=Path)
    options=parser.parse_args()
    folder=options.directory
    base=load(folder,'base')
    corpus=(ROOT/'评测数据/cases.jsonl').read_bytes()
    assert hashlib.sha256(corpus).hexdigest()=='86edc8e2e97f0735f3bcdc3bf22ad1acb23623b3bcbc0519ddfabda4f93d33b7'
    cases=[r for r in map(json.loads,corpus.splitlines()) if r['split']=='acceptance']
    assert len(base)==len(cases)==200
    assert all(all(b[k]==v for k,v in r.items()) for b,r in zip(base,cases))
    rows=[]
    report=['# 鲸输入法 0.9.0 选词对比','',
            '在同一台 Apple Silicon Mac 上使用原有 200 条公开验收题，逐题核对编号、首选及前 16 个候选的顺序。169 条有标准答案，10 条检查原序，21 条只检查词库覆盖。5 条无需重排，每组有 195 次请求。基础首选命中 52/169（30.8%）。','',
            '| 模型 | 空格首选 | 修正 | 误改 | 建议优先 | 建议误改 | 返回 / 195 | P50 / P95（ms）| 对照保留 / 10 | 预热（秒）|',
            '|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|']
    for name,title in MODELS.items():
        data=load(folder,name)
        if len(data)!=200:
            raise ValueError(f'{name} has {len(data)} rows')
        batch=[trial(name,r,b) for r,b in zip(data,base)]
        rows.extend(batch)
        summary=summarize(batch)
        a,fix,wrong=summary['space']
        b,_,regress=summary['pick']
        warm=folder/(name+'.warm')
        seconds=round(json.loads(warm.read_text())['warm_ms']/1000,2) if warm.exists() else '—'
        report.append(f"| {title} | {a}（{a/169:.1%}）| {fix} | {wrong} | {b}（{b/169:.1%}）| {regress} | {summary['returned']} | {summary['p50']} / {summary['p95']} | {summary['control']} | {seconds} |")
        print(report[-1])
    retry=folder/'qwen4.retry'
    if retry.exists():
        recovered=[r for r in map(json.loads,retry.read_text().splitlines()) if 'suggestion' in r]
        report.extend(['',f'Qwen4 的 acc-060、061、062 首次请求约 3.2 秒后失败，单独重试有 {len(recovered)} 条返回有效候选。表中保留首次结果，失败时使用基础首选。'])
    report.extend(['','## 计分与限制','',
        '- 空格首选按当前提首规则计算。PG200、Nova 和组合模式取输入会话实际首项。Jev 直连结果按置信度和候选概率均达 90%、完整可上屏且允许提升的规则回放。Ollama 只提供建议，保留词库首项。',
        '- 建议优先表示直接采用模型推荐的模拟结果。组合模式已提首时取提首项，否则取 Tab 建议。无建议或推理失败时沿用原首选。误改只数原本答对、变更后答错的题。',
        '- 延迟从最后按键或发起排位请求到返回，包含 Jev 和 Ollama 固有的 180 ms 停顿。两列为有效返回的中位数和第 95 百分位。失败单独计入分母，未调用不计时。组合模式等两个模型完成。',
        '- Ollama 逐个加载，预热列计固定短请求（含加载），不计入 200 题延迟。首次冷启动的 Tev 多次超过 3 秒，预热后再从头测。可返回合法候选与能提高首选准确率是两个不同指标。',
        '- 这是固定公开样例的对比。自动选模把各模式的实测首选表现作为冷启动参考，因此这批题不能用于独立证明自动选模的泛化收益。',''])
    (folder/'report.md').write_text('\n'.join(report))
    with (folder/'trials.csv').open('w',encoding='utf-8-sig',newline='') as output:
        writer=csv.DictWriter(output,fieldnames=list(rows[0]),lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


if __name__=='__main__':
    main()
