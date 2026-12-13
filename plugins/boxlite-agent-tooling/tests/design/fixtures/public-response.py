

# Appended only to the fixture copy of the broker. Keep the real prefetch parser.
def public_fetch(url, curl, identifiers=()):
    if not url.startswith("https://api.github.com/repos/example/"):
        raise ValueError("unavailable fixture URL")
    path = os.environ.get("DESIGN_PUBLIC_FIXTURE") or os.environ.get("DOC_RESPONSE") or os.environ["DOC_FIXTURE"]
    return Path(path).read_text()
