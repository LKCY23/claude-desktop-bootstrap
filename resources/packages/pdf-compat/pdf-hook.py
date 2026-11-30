#!/usr/bin/env python3
"""SessionStart only: report fixed native PDF tools; never read files or rewrite Read."""
import argparse,json,os,subprocess,sys
from pathlib import Path
os.umask(0o077)
def run():
    parser=argparse.ArgumentParser();parser.add_argument('--renderer',required=True);parser.add_argument('--tool',required=True);args=parser.parse_args()
    event=json.loads(sys.stdin.buffer.read(262145))
    if event.get('hook_event_name')!='SessionStart':return
    renderer=Path(args.renderer);tool=Path(args.tool)
    if not renderer.is_absolute() or renderer.resolve()!=renderer or not renderer.is_file() or not os.access(renderer,os.X_OK):raise ValueError('renderer_missing')
    if tool.resolve()!=tool or not tool.is_file() or not os.access(tool,os.X_OK) or not (tool.parent/'pdfinfo').is_file():raise ValueError('fixed_tools_missing')
    if subprocess.run([str(renderer),'--version'],capture_output=True,text=True,timeout=3).stdout.strip()!='Bootstrap PDF 1.0.0':raise ValueError('renderer_version_unknown')
    if os.environ.get('BOOTSTRAP_PDF_RENDERER')!=str(renderer) or str(tool.parent) not in os.environ.get('PATH','').split(':'):raise ValueError('native_pdf_path_not_active')
    print(json.dumps({'hookSpecificOutput':{'hookEventName':'SessionStart','additionalContext':'Fixed macOS PDF tools are available to native Read in this process. Original file paths and native permission checks are unchanged. No OCR or permission grant is added.'}}))
try:run()
except (ValueError,KeyError,TypeError,OSError,subprocess.SubprocessError):
    print(json.dumps({'hookSpecificOutput':{'hookEventName':'SessionStart','additionalContext':'PDF tool check failed. Check the renderer and fixed resource binding in Bootstrap. This hook did not change native PATH, Read parameters or permissions.'}}))
