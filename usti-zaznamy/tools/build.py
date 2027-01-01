# puts src/index.html and src/app.js together into zaznamy/index.html; the address and the public key of the database come from the game
import os, re, shutil
H = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'); G = os.path.join(H, '../usti-pizza')
m = re.search(r"const NET = \{url: '([^']+)', key: '(sb_publishable_[^']+)'", open(os.path.join(G, 'index.html'), encoding='utf-8').read())
js = open(os.path.join(H, 'src/app.js'), encoding='utf-8').read().replace('%%URL%%', m[1]).replace('%%KEY%%', m[2])
assert '</script' not in js
open(os.path.join(H, 'zaznamy/index.html'), 'w', encoding='utf-8').write(open(os.path.join(H, 'src/index.html'), encoding='utf-8').read().replace('%%JS%%', js))
shutil.copy(os.path.join(G, 'apple-touch-icon.png'), os.path.join(H, 'zaznamy/ikona.png')); print('ok')
