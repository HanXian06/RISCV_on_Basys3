"""RV32I UART bridge with project-local dependencies."""
import sys
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
if (BASE / '_vendor').is_dir():
    sys.path.insert(0, str(BASE / '_vendor'))
