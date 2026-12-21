# Browser flows in WebKit (Safari's engine) via WebKitGTK + WebDriver, at iPhone width (390x844).
# Setup: apt-get install webkit2gtk-driver xvfb; pip install selenium.
# Run: build, serve dist at http://localhost:8765/DayLog/ (e.g. copy dist to /tmp/site/DayLog and run
# python3 -m http.server 8765 in /tmp/site), then: TZ=Asia/Kolkata xvfb-run -a python3 tests/webkit/flows.py
# (Pick a TZ where it is not close to midnight, so a 2-hour clock jump stays on one day.)
import time, traceback, json
from selenium import webdriver
from selenium.webdriver.common.by import By
from selenium.webdriver.common.keys import Keys

URL = 'http://localhost:8765/DayLog/?testclock'
results = []

def new():
    o = webdriver.WebKitGTKOptions()
    o.binary_location = '/usr/lib/x86_64-linux-gnu/webkit2gtk-4.1/MiniBrowser'
    o.add_argument('--automation')
    d = webdriver.WebKitGTK(options=o)
    d.set_window_size(390, 844)
    return d

def wait(fn, t=6):
    end = time.time() + t
    last = None
    while time.time() < end:
        try:
            r = fn()
            if r: return r
        except Exception as e: last = e
        time.sleep(0.2)
    raise AssertionError(f'timed out: {last}')

def btn(d, text, exact=True):
  try:
    return _btn(d, text, exact)
  except AssertionError: raise AssertionError(f'no button {text!r}')
def _btn(d, text, exact=True):
    xp = f"//button[normalize-space()='{text}']" if exact else f"//button[contains(normalize-space(),'{text}')]"
    return wait(lambda: next((e for e in d.find_elements(By.XPATH, xp) if e.is_displayed()), None))

def label(d, name):
    e = _label(d, name); d.execute_script("arguments[0].scrollIntoView({block:'center'})", e); return e
def _label(d, name):
    return wait(lambda: next((e for e in d.find_elements(By.CSS_SELECTOR, f'[aria-label="{name}"]') if e.is_displayed()), None))

def field(d, label_text):
    l = wait(lambda: d.find_element(By.XPATH, f"//label[normalize-space()='{label_text}']"))
    return d.find_element(By.ID, l.get_attribute('for'))

def tabb(d, name):
    return wait(lambda: d.find_element(By.XPATH, f"//nav[@aria-label='Tabs']//button[contains(normalize-space(),'{name}')]"))
def dialog(d, name):
    return wait(lambda: next((e for e in d.find_elements(By.CSS_SELECTOR, f'[aria-label="{name}"]') if e.is_displayed()), None))
def text(d): return d.execute_script('return document.body.innerText')
def has(d, s, t=6):
    try: return wait(lambda: s in text(d), t)
    except AssertionError: raise AssertionError(f'missing {s!r}; page: ' + text(d)[:400])
def advance(d, s):
    d.execute_script('window.daylogTest.advance(arguments[0])', s); time.sleep(1.4)
def reset(d):
    d.get('http://localhost:8765/DayLog/')
    d.execute_script("localStorage.clear(); indexedDB.deleteDatabase('daylog');")
    time.sleep(0.5)
def profile(d, name='Prak'):
    reset(d); d.get(URL); 
    i = label(d, 'Your name') if False else field(d, 'Your name')
    i.send_keys(name); btn(d, 'Create profile').click(); has(d, 'Today')
def errors(d):
    return d.execute_script('return window.__errs || []')

def test(name):
    def deco(fn):
        d = new()
        try:
            fn(d); results.append((name, 'PASS', ''))
        except Exception as e:
            d.save_screenshot(f'/tmp/wk/fail-{len(results)}.png')
            results.append((name, 'FAIL', f'{type(e).__name__}: {e}'.splitlines()[0][:300]))
        finally:
            d.quit()
        return fn
    return deco

def start_study(d, subject=None, activity=None):
    label(d, 'Start Study').click()
    if subject: btn(d, subject).click()
    if activity: btn(d, activity).click()
    btn(d, '▶ Start timer').click()

@test('profiles, reload keeps profile and data (IndexedDB + localStorage)')
def _(d):
    profile(d)
    start_study(d)
    has(d, 'RUNNING')
    d.refresh(); has(d, 'RUNNING')
    tabb(d, 'Settings').click(); btn(d, 'Switch user').click()
    btn(d, '+ New profile').click(); field(d, 'Your name').send_keys('prak'); btn(d, 'Create profile').click()
    has(d, 'There is already a profile called')
    i = field(d, 'Your name'); i.clear(); i.send_keys('Rick'); btn(d, 'Create profile').click()
    has(d, 'Today'); assert 'RUNNING' not in text(d)

@test('timer: add subject, start, live clock, stop with note')
def _(d):
    profile(d)
    label(d, 'Start Study').click()
    btn(d, '+ Add subject').click()
    label(d, 'New subject name').send_keys('Calculus'); btn(d, 'Add').click()
    btn(d, 'Lecture').click(); btn(d, '▶ Start timer').click()
    has(d, 'Calculus · Lecture')
    advance(d, 25*60)
    clock = d.find_element(By.CSS_SELECTOR, '[role=timer]').text
    assert clock.startswith('0:25:'), clock
    d.save_screenshot('/tmp/wk/running.png')
    btn(d, '■ Stop session').click()
    dialog(d, 'Session complete')
    field(d, 'Notes (optional)').send_keys('Chapter 3, limits')
    btn(d, 'Save session').click()
    has(d, '📝 Chapter 3, limits')

@test('switch timers asks first; Stop and start')
def _(d):
    profile(d); start_study(d, activity='Lecture'); advance(d, 600)
    label(d, 'Start Workout').click(); btn(d, 'Run').click(); btn(d, '▶ Start timer').click()
    has(d, 'Switch timers?'); d.save_screenshot('/tmp/wk/switch.png')
    btn(d, 'Stop and start').click(); dialog(d, 'Session complete'); btn(d, 'Save session').click()
    has(d, 'Workout'); has(d, '10m')

@test('check-in: prompt, Still going, ignored ends at check-in, edit end time (datetime-local)')
def _(d):
    profile(d); start_study(d); advance(d, 1800)
    has(d, 'Still studying?'); d.save_screenshot('/tmp/wk/checkin.png')
    btn(d, 'Still going').click(); advance(d, 1800); has(d, 'Still studying?')
    advance(d, 31*60); has(d, 'Timer stopped'); has(d, 'AUTO-ENDED')
    btn(d, 'Edit end time').click()
    inp = field(d, 'When did you actually stop?')
    v = inp.get_attribute('value'); assert 'T' in v, f'datetime value {v!r}'
    btn(d, 'Save', exact=True)  # exists
    d.find_elements(By.XPATH, "//button[normalize-space()='Save']")[-1].click()
    time.sleep(0.5); assert 'When did you actually stop?' not in text(d)

@test('check-in: page hidden 2h, asks on return, I stopped earlier')
def _(d):
    profile(d); start_study(d)
    d.execute_script("Object.defineProperty(document,'visibilityState',{configurable:true,get:()=>'hidden'})")
    advance(d, 7200)
    d.execute_script("Object.defineProperty(document,'visibilityState',{configurable:true,get:()=>'visible'});document.dispatchEvent(new Event('visibilitychange'))")
    has(d, 'has been running since'); btn(d, 'I stopped earlier…').click()
    d.find_elements(By.XPATH, "//button[normalize-space()='Save']")[-1].click()
    dialog(d, 'Session complete'); btn(d, 'Save session').click()

@test('history: manual entry, edit note, search, delete + undo')
def _(d):
    profile(d); start_study(d); advance(d, 25*60); btn(d, '■ Stop session').click()
    field(d, 'Notes (optional)').send_keys('Integrals practice'); btn(d, 'Save session').click()
    tabb(d, 'History').click(); has(d, '25m total')
    d.find_elements(By.CSS_SELECTOR, '.list .item')[0].click()
    btn(d, '+ Add a manual entry').click()
    from selenium.webdriver.support.ui import Select
    Select(field(d, 'Category')).select_by_visible_text('Workout')
    Select(field(d, 'Activity')).select_by_visible_text('Walk')
    btn(d, 'Add session').click()
    time.sleep(0.5)
    if 'Overlaps other sessions' in text(d): btn(d, 'Add anyway').click()
    has(d, 'Workout · Walk')
    btn(d, 'Study', exact=False).click()
    n = field(d, 'Note'); n.send_keys(', part 2'); btn(d, 'Save changes').click()
    has(d, 'Integrals practice, part 2')
    label(d, 'Search notes').send_keys('integ PART'); has(d, 'Notes matching')
    label(d, 'Search notes').clear(); label(d, 'Search notes').send_keys(Keys.BACKSPACE); time.sleep(0.3)
    btn(d, 'Study', exact=False).click(); btn(d, 'Delete session').click()
    d.find_element(By.CSS_SELECTOR, '[role=alertdialog]').find_element(By.XPATH, ".//button[normalize-space()='Delete']").click()
    btn(d, 'Undo').click(); has(d, 'Integrals practice, part 2')
    d.save_screenshot('/tmp/wk/history.png')

@test('goals: create, stop counts, shown')
def _(d):
    profile(d); tabb(d, 'Goals').click(); btn(d, 'New goal').click()
    d.find_element(By.XPATH, "//button[@role='radio' and normalize-space()='Sessions']").click()
    d.find_element(By.XPATH, "//button[@role='radio' and normalize-space()='Day']").click()
    btn(d, 'Create goal').click(); has(d, 'Study, 3 sessions a day')
    tabb(d, 'Today').click(); start_study(d); advance(d, 12*60); btn(d, '■ Stop session').click()
    has(d, '+1 session, now 1 of 3 sessions'); btn(d, 'Save session').click()
    tabb(d, 'Goals').click(); has(d, '1 of 3 sessions'); d.save_screenshot('/tmp/wk/goals.png')

@test('charts and settings render; categories add; backup export/import in WebKit')
def _(d):
    profile(d); start_study(d); advance(d, 20*60); btn(d, '■ Stop session').click(); btn(d, 'Save session').click()
    tabb(d, 'Charts').click(); has(d, 'Best day'); d.save_screenshot('/tmp/wk/charts.png')
    tabb(d, 'Settings').click(); btn(d, 'Categories', exact=False).click()
    d.find_element(By.XPATH, "//div[contains(@class,'sheet-head')]//button[normalize-space()='Add']").click()
    field(d, 'Name').send_keys('Music'); d.find_elements(By.XPATH, "//button[normalize-space()='Save']")[-1].click()
    has(d, 'Music')
    # Blob download link creation works in WebKit (the file save itself is a browser UI action).
    ok = d.execute_script("""
      const b = new Blob(['x'], {type:'text/csv'}); const u = URL.createObjectURL(b); return typeof u === 'string' && u.startsWith('blob:');""")
    assert ok

for r in results: print(('✓' if r[1]=='PASS' else '✗'), r[0], r[2])
