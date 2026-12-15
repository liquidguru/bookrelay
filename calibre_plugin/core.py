"""Filesystem operations shared by the Calibre job and offline tests."""
import os
from pathlib import Path
import re
import shutil
import time
import uuid

FORMATS = ('EPUB', 'AZW3', 'MOBI', 'PDF', 'CBZ')
AGE = 60 * 86400
OWN = re.compile(r'.+ - .+ \[[0-9a-f]{8}\]\.(?:epub|azw3|mobi|pdf|cbz)')
INVALID = re.compile(r'[<>:"/\\|?*\x00-\x1f\x7f]')


def preferred(formats):
    available = {fmt.upper() for fmt in formats}
    return next((fmt for fmt in FORMATS if fmt in available), None)


def clean(value, budget):
    value = INVALID.sub('_', value or '').strip(' .')
    value = value.encode()[:budget].decode(errors='ignore').rstrip(' .') or 'Unknown'
    if re.match(r'^(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *(\.|$)', value, re.I):
        value = '_' + value
    return value


def filename(title, authors, fmt):
    return f'{clean(title, 120)} - {clean(authors, 70)} [{uuid.uuid4().hex[:8]}].{fmt.lower()}'


def prune(folder, now):
    for path in folder.iterdir():
        if OWN.fullmatch(path.name) and not path.is_symlink() and path.is_file():
            if path.stat().st_mtime < now - AGE:
                path.unlink()


def publish(folder, title, authors, fmt, stream, update):
    while True:
        target = folder / filename(title, authors, fmt)
        tmp = target.with_name(target.name + '.tmp')
        if target.exists():
            continue
        try:
            output = tmp.open('x+b')
            break
        except FileExistsError:
            continue
    try:
        with output:
            shutil.copyfileobj(stream, output)
            output.seek(0)
            update(output)
        if not tmp.stat().st_size:
            raise ValueError('Empty export')
        os.utime(tmp, None)
        os.replace(tmp, target)
    finally:
        tmp.unlink(missing_ok=True)
    return target


def send(db, ids, inbox, update_metadata, **job_options):
    if not inbox.strip():
        return 'Set the inbox folder in Preferences → Plugins → BookRelay → Customize before sending books.'
    folder = Path(inbox)
    try:
        reachable = folder.is_absolute() and folder.is_dir()
    except OSError:
        reachable = False
    if not reachable:
        return f'Inbox unreachable. Check the drive and folder path.\n{inbox}'
    issues = []
    sent = 0
    for book_id in ids:
        title = str(book_id)
        try:
            mi = db.get_metadata(book_id)
            title = mi.title
            fmt = preferred(db.formats(book_id) or ())
            if not fmt:
                issues.append(f'{title} — no supported format')
                continue
            with db.format(book_id, fmt, as_file=True) as stream:
                publish(folder, title, ' & '.join(mi.authors), fmt, stream,
                        lambda out: update_metadata(out, mi, fmt.lower()))
            sent += 1
        except OSError as exc:
            issues.append(f'{title} — check inbox drive and file access ({exc})')
        except Exception as exc:
            issues.append(f'{title} — export failed ({exc})')
    if sent:
        try:
            prune(folder, time.time())
        except OSError as exc:
            issues.append(f'Inbox cleanup failed ({exc})')
    return '\n'.join([f'Sent {sent} of {len(ids)}.', *issues])
