"""Generate real playthroughs for forward-only books, independently of the Swift player.

Only flags read downstream affect the reachable instructions. Merge equivalent
frontiers, record a witness for each block, choice and stop, then choose complete
runs that cover their union. Never inject an internal position to fake coverage.
"""
import argparse
import collections
import itertools
import json
import operator
from pathlib import Path

PREDICATE = {'<':operator.lt, '>':operator.gt, '==':operator.eq, '!=':operator.ne,
             '<=':operator.le, '>=':operator.ge}

def passes(node, flags):
    return all(PREDICATE[t['op']](flags.get(t['flag'], 0), t['value'])
               for t in node.get('tests', ()))

class Routes:
    def __init__(self, story):
        self.story = story
        flow = story['flow']
        self.code = code = flow['code']
        self.roots = [flow[k] for k in ('start', 'additional') if k in flow]
        self.live = live = [None] * len(code)
        self.skip = skip = [None] * len(code)
        self.blocks = set(self.roots)
        self.toggles = {s['flag'] for s in story.get('toggles', [])}
        self.options = set()
        self.terminals = set()
        self.blocks.update(flow['entries'].values())
        for i, op in enumerate(code):
            if 'choices' in op:
                for j, choice in enumerate(op['choices']):
                    self.blocks.add(choice['target'])
                    self.options.add((i,j))
            elif 'target' in op:
                self.blocks.add(op['target'])
            elif op.get('end'):
                self.terminals.add(i)
        for i in reversed(range(len(code))):
            op = code[i]
            succ = []
            if 'choices' in op:
                succ = [x['target'] for x in op['choices']]
            elif 'target' in op:
                succ.append(op['target'])
                if op.get('tests'):
                    succ.append(i+1)
            elif not op.get('end') and not op.get('unavailable'):
                succ.append(i+1)
            if any(j <= i or j >= len(code) for j in succ):
                raise ValueError(('this coverage oracle requires a forward DAG',i))
            used = {f for j in succ for f in live[j]}
            if 'set' in op:
                used.discard(op['set'])
            for obj in [op, *op.get('choices', ())]:
                used.update(t['flag'] for t in obj.get('tests', ()))
            live[i] = tuple(sorted(used))
            if 'line' in op:
                skip[i] = skip[i+1] if 'line' in code[i+1] and i+1 not in self.blocks else i+1

    def step(self, i, flags):
        op = self.code[i]
        if 'line' in op:
            return self.skip[i]
        if 'set' in op:
            flags[op['set']] = op['value']
        elif 'add' in op:
            f = op['add']
            flags[f] = flags.get(f, 0) + op['value']
        elif 'target' in op:
            if passes(op, flags):
                return op['target']
        else:
            raise ValueError(('unexpected instruction',i))
        return i+1

    def options_at(self, i, flags):
        choices = [(j,v['target']) for j,v in enumerate(self.code[i]['choices']) if passes(v,flags)]
        if not choices:
            raise ValueError(('empty live menu',i))
        return choices

    def witnesses(self):
        prefixes = {}
        seen = collections.defaultdict(set)
        reachable = set()
        pending = []
        for start in self.roots:
            relevant = tuple(sorted(self.toggles.intersection(self.live[start])))
            if len(relevant) > 15:
                raise ValueError('split display preferences into smaller independent test groups')
            for values in itertools.product((0,1), repeat=len(relevant)):
                bits = tuple(zip(relevant,values))
                pending.append((start,dict(bits), (start,bits,())))
        while pending:
            i, flags, prefix = pending.pop()
            while True:
                signature = tuple(flags.get(f,0) for f in self.live[i])
                if signature in seen[i]:
                    break
                seen[i].add(signature)
                op = self.code[i]
                prefixes.setdefault((i,-1),prefix)
                if 'choices' in op:
                    for pos,(actual,target) in enumerate(self.options_at(i,flags)):
                        plan = (prefix[0],prefix[1],prefix[2]+(pos,))
                        prefixes.setdefault((i,actual),plan)
                        pending.append((target,flags.copy(),plan))
                    break
                if op.get('end') or op.get('unavailable'):
                    break
                if 'line' in op and i not in reachable:
                    reachable.update(range(i,self.skip[i]))
                i = self.step(i,flags)
        self.states = sum(map(len,seen.values()))
        self.reached = reachable
        return prefixes

    def replay(self, prefix):
        start, bits, decisions = prefix
        flags = dict(bits)
        covered = set()
        steps = []
        i = start
        count = 0
        while True:
            covered.add((i,-1))
            op = self.code[i]
            if op.get('end') or op.get('unavailable'):
                steps.append([i,i,-2])
                break
            if 'choices' in op:
                shown = self.options_at(i,flags)
                j = decisions[count] if count < len(decisions) else 0
                actual,target = shown[j]
                steps.append([i,i,j])
                covered.add((i,actual))
                count += 1
                i = target
                continue
            if 'line' in op:
                steps.append([i,self.skip[i]-1,-1])
            i = self.step(i,flags)
        if count < len(decisions):
            raise ValueError('inactive selection in witness')
        return covered,dict(start=start,bits=bits,steps=steps,flags=sorted(flags.items()))

    def generate(self):
        prefixes = self.witnesses()
        plans = [self.replay(p) for p in dict.fromkeys(prefixes.values())]
        needed = set(prefixes)
        result = []
        while needed:
            cover,plan = max(plans,key=lambda p:len(p[0]&needed))
            if not cover & needed:
                raise ValueError('witness mismatch')
            result.append(plan)
            needed -= cover
        lines = {op['line'] for op in self.code if 'line' in op}
        missed = lines-{self.code[i]['line'] for i in self.reached}
        missing_choices = self.options - prefixes.keys()
        missing_stops = [i for i in sorted(self.terminals) if (i,-1) not in prefixes]
        # Consecutive end instructions can be defensive returns after nested
        # subroutines. Count them separately when no valid state can take them.
        entries = set(self.story['flow']['entries'].values())
        guard_returns = [i for i in missing_stops if i > 0 and self.code[i-1].get('end')
                         and i not in entries and i not in self.roots]
        missing_stops = sorted(set(missing_stops)-set(guard_returns))
        inaccessible = [i for i,_ in prefixes if self.code[i].get('unavailable')]
        summary = dict(roots=len(self.roots),lines=len(lines),seen=len(lines)-len(missed),
                       options=len(self.options),testedOptions=len(self.options)-len(missing_choices),
                       stops=len(self.terminals)-len(guard_returns),guardReturns=len(guard_returns),
                       testedStops=len(self.terminals)-len(guard_returns)-len(missing_stops),
                       states=self.states,playthroughs=len(result),unavailable=len(inaccessible))
        return dict(summary=summary,guardReturns=guard_returns,playthroughs=result,
                    diagnostics=dict(missingLines=sorted(missed),missingOptions=sorted(missing_choices),
                                     missingStops=missing_stops,inaccessible=inaccessible))

def fixture():
    # Original synthetic material. Include a setting, a score threshold, a
    # state-dependent menu, three endings, a separate episode and a long run.
    lines = []
    code = []
    def line():
        key = 'dock.'+str(len(lines))
        code.append(dict(line=key))
        lines.append(dict(id=key,zh='岸边的灯还亮着。'))
    for _ in range(24000):
        line()
    for n in range(6):
        i = len(code)
        code.append(dict(choices=[dict(label='向东',target=i+1),dict(label='向西',target=i+4)]))
        code.append(dict(add=17,value=1))
        line()
        code.append(dict(target=i+5))
        line()
    i = len(code)
    code.append(dict(target=i+2,tests=[dict(flag=22,op='==',value=0)]))
    line()
    line()
    i = len(code)
    code.append(dict(choices=[dict(label='码头',target=i+1),
         dict(label='灯塔',target=i+3,tests=[dict(flag=17,op='>=',value=3)])]))
    line()
    code.append(dict(end=True))
    line()
    code.append(dict(end=True))
    other = len(code)
    line()
    code.append(dict(end=True))
    return dict(id='org.example.lantern',title='海港',start='dock',
                toggles=[dict(flag=22,enabled=True,label='雾灯')],
                scenes=[dict(id='dock',title='长堤',lines=lines)],
                flow=dict(start=0,additional=other,entries=dict(dock=0),code=code))

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('story',type=Path)
    parser.add_argument('--fixture',action='store_true')
    parser.add_argument('--strict',action='store_true')
    options = parser.parse_args()
    if options.fixture:
        options.story.write_text(json.dumps(fixture(),ensure_ascii=False),encoding='utf8')
    story = json.loads(options.story.read_bytes())
    data = Routes(story).generate()
    options.story.with_suffix('.routes.json').write_text(json.dumps(data,separators=(',',':')),encoding='utf8')
    print(data['summary'])
    if options.strict and any(data['diagnostics'].values()):
        raise SystemExit('Some stops cannot be reached from a normal session')

