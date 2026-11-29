"""Build one PDF per lab question from docs/*.md, embedding evidence logs.

Usage: python scripts/build-pdfs.py      -> submission/Q<n>-<name>.pdf
Needs: `pip install markdown`, Microsoft Edge (headless print-to-PDF).
"""
import html
import os
import pathlib
import re
import subprocess

import markdown

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "submission"
BUILD = OUT / "html"
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
ANSI = re.compile(r"\x1b\[[0-9;]*m|\[[0-9;]*m(?=\S)")
REPO = "https://github.com/diksha12345612/lab4"

DOCS = [
    ("01-disaster-recovery.md", "Q1-Disaster-Recovery"),
    ("02-ci-automated-testing.md", "Q2-CI-Automated-Testing"),
    ("03-blue-green.md", "Q3-Blue-Green-Deployment"),
    ("04-gitops.md", "Q4-GitOps-Delivery"),
    ("05-advanced-deployment-strategies-report.md", "Q5-Advanced-Deployment-Strategies-Report"),
    ("06-secret-management.md", "Q6-Secret-Management"),
    ("07-canary.md", "Q7-Canary-Deployment"),
]

# Key configuration files appended to each PDF so the submission is self-contained.
APPENDIX = {
    "Q1": ["scripts/dr.sh", "dr/primary.yaml", "dr/standby.yaml", "dr/entrypoint.yaml"],
    "Q2": ["ci/Jenkinsfile", ".github/workflows/ci.yml", "Dockerfile", "scripts/ci-local.sh"],
    "Q3": ["k8s/blue-green/blue-green.yaml", "scripts/blue-green.sh"],
    "Q4": ["gitops/argocd/application.yaml", "gitops/apps/demo/deployment.yaml", "gitops/apps/demo/kustomization.yaml", "scripts/gitops-demo.sh"],
    "Q5": [],
    "Q6": ["secrets/app-with-vault.yaml", "secrets/lab4-app-policy.hcl", "secrets/vault.yaml", "scripts/secrets-demo.sh"],
    "Q7": ["k8s/canary/canary.yaml", "scripts/canary.sh", "k8s/canary/argo-rollout.yaml"],
}

CSS = """
@page { size: A4; margin: 16mm 14mm; }
body { font-family: 'Segoe UI', Arial, sans-serif; font-size: 10.5pt; line-height: 1.45; color: #1b1f24; }
h1 { font-size: 19pt; border-bottom: 3px solid #2f6fdf; padding-bottom: 6px; margin-top: 0; }
h2 { font-size: 13.5pt; color: #1d4fae; margin-top: 20px; border-bottom: 1px solid #d0d7de; padding-bottom: 3px; }
h3 { font-size: 11.5pt; margin-top: 14px; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; font-size: 9.3pt; page-break-inside: avoid; }
th, td { border: 1px solid #c9d1d9; padding: 4px 6px; text-align: left; vertical-align: top; }
th { background: #eef3fb; }
tr:nth-child(even) td { background: #fafbfc; }
code { font-family: Consolas, 'Courier New', monospace; font-size: 9pt; background: #f2f4f7; padding: 0 3px; border-radius: 3px; }
pre { background: #0f172a; color: #e2e8f0; padding: 8px 10px; border-radius: 6px; font-size: 7.6pt; line-height: 1.3;
      white-space: pre-wrap; word-break: break-all; }
pre code { background: none; color: inherit; padding: 0; font-size: inherit; }
.meta { color: #57606a; font-size: 9pt; margin-bottom: 10px; }
.appendix h2 { page-break-before: always; }
"""


def read_clean(rel):
    text = (ROOT / rel).read_text(encoding="utf-8", errors="replace")
    return ANSI.sub("", text).replace("\r\n", "\n").rstrip()


def expand_includes(md):
    def repl(m):
        rel = m.group(1).strip()
        return f"*Source: `{rel}`*\n\n```text\n{read_clean(rel)}\n```"
    return re.sub(r"<!--\s*include:\s*(.+?)\s*-->", repl, md)


def build(md_name, out_name):
    qkey = out_name.split("-")[0]
    md = expand_includes((ROOT / "docs" / md_name).read_text(encoding="utf-8"))
    body = markdown.markdown(md, extensions=["tables", "fenced_code"])
    appendix = ""
    if APPENDIX[qkey]:
        parts = ["<div class='appendix'><h2>Appendix – configuration files</h2>"]
        for rel in APPENDIX[qkey]:
            parts.append(f"<h3>{html.escape(rel)}</h3><pre><code>{html.escape(read_clean(rel))}</code></pre>")
        parts.append("</div>")
        appendix = "".join(parts)
    page = (f"<!doctype html><html><head><meta charset='utf-8'><title>{out_name}</title><style>{CSS}</style></head><body>"
            f"<div class='meta'>Lab 4 – Advanced Deployment Strategies &amp; Enterprise DevOps · {qkey} · Repository: {REPO}</div>"
            f"{body}{appendix}</body></html>")
    BUILD.mkdir(parents=True, exist_ok=True)
    html_path = BUILD / f"{out_name}.html"
    html_path.write_text(page, encoding="utf-8")
    pdf_path = OUT / f"{out_name}.pdf"
    subprocess.run([EDGE, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                    f"--print-to-pdf={pdf_path}", html_path.as_uri()],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    print(f"{pdf_path.relative_to(ROOT)}  {os.path.getsize(pdf_path) // 1024} KB")


if __name__ == "__main__":
    for md_name, out_name in DOCS:
        build(md_name, out_name)
