import json
import os
import tempfile
from pathlib import Path
from ...config import get_settings


def enabled():
    try:
        return json.loads((get_settings().data_dir / 'cover-module.json').read_text()).get('enabled') is True
    except (OSError, ValueError):
        return False


def configure(value: bool):
    if type(value) is not bool:
        raise ValueError('Stato modulo non valido')
    root = get_settings().data_dir
    root.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix='.cover-module-', dir=root)
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump({'enabled': value}, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(name, root / 'cover-module.json')
    finally:
        Path(name).unlink(missing_ok=True)
    return {'enabled': value, 'data_preserved': True}
