#!/usr/bin/env python3
"""Exercise the actual demo server using only Python's standard library."""
import json
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import sys
import tempfile

ROOT = "http://127.0.0.1:8080/odata/"

def request(path, method="GET", data=None, headers=None, status=200):
    body = None if data is None else json.dumps(data).encode()
    h = dict(headers or {})
    if body is not None:
        h["Content-Type"] = "application/json"
    req = urllib.request.Request(ROOT + path, data=body, headers=h, method=method)
    try:
        response = urllib.request.urlopen(req, timeout=5)
    except urllib.error.HTTPError as error:
        response = error
    with response:
        raw = response.read()
        assert response.status == status, (method, path, status, response.status, raw)
        assert response.headers.get("OData-Version") == "4.0", (method, path, response.headers)
        return raw, response.headers

def document(path, **kwargs):
    raw, headers = request(path, **kwargs)
    return json.loads(raw), headers

def query(**options):
    return "Products?" + urllib.parse.urlencode({"$" + k: v for k, v in options.items()})

def run():
    doc, _ = document("")
    assert any(e["name"] == "Products" for e in doc["value"])
    xml, _ = request("$metadata")
    tree = ET.fromstring(xml)
    ns = {"edm": "http://docs.oasis-open.org/odata/ns/edm"}
    assert tree.find(".//edm:EntitySet[@Name='Products']", ns) is not None
    doc, _ = document(query(filter="ID gt 0", select="Name", orderby="ID desc", top=1, skip=0, count="true"))
    assert doc["value"] == [{"Name": "Monitor"}] and doc["@odata.count"] == 2, doc
    doc, _ = document(query(orderby="ID asc", skip=1, top=1))
    assert doc["value"][0]["ID"] == 2
    request(query(filter="Unknown eq 1"), status=400)
    request(query(expand="Other"), status=501)
    request(query(top=-1), status=400)

    value = {"ID": 100, "Name": "Created"}
    doc, h = document("Products", method="POST", data=value, status=201)
    tag = h["ETag"]
    assert tag and doc["@odata.etag"] == tag
    assert h["Location"].endswith("/Products(100)")
    doc, h = document("Products(100)")
    assert doc["Name"] == "Created" and h["ETag"] == tag
    request("Products", method="POST", data=value, status=409)
    request("Products(100)", method="PATCH", data={"Name": "Changed"}, status=428)
    doc, h = document("Products(100)", method="PATCH", data={"Name": "Changed"}, headers={"If-Match": tag})
    new_tag = h["ETag"]
    assert new_tag != tag and doc["Name"] == "Changed"
    request("Products(100)", method="PATCH", data={"Name": "Stale"}, headers={"If-Match": tag}, status=412)
    request("Products(100)", method="PATCH", data={"ID": 101}, headers={"If-Match": new_tag}, status=400)
    doc, h = document("Products(100)", method="PUT", data={"ID": 100, "Name": "Replaced"}, headers={"If-Match": new_tag})
    assert doc["Name"] == "Replaced"
    raw, _ = request("Products(100)", method="DELETE", headers={"If-Match": h["ETag"]}, status=204)
    assert not raw
    request("Products(100)", status=404)

    doc, h = document("SiteProducts", method="POST", data={"ID": 7, "Site": "A", "Name": "Composite"}, status=201)
    assert h["Location"].endswith("/SiteProducts(ID=7,Site='A')")
    path = "SiteProducts(ID=7,Site='A')"
    doc, h = document(path)
    assert doc["Name"] == "Composite"
    request("SiteProducts(ID=7)", status=400)
    request(path, method="DELETE", headers={"If-Match": h["ETag"]}, status=204)
    assert tree.find(".//edm:FunctionImport[@Name='CheckAvailability']", ns) is not None
    assert tree.find(".//edm:ActionImport[@Name='ReleaseOrder']", ns) is not None
    doc, _ = document("CheckAvailability(ID=1)")
    assert doc["value"] is True
    doc, _ = document("CheckAvailability(ID=0)")
    assert doc["value"] is False
    request("CheckAvailability(ID=2147483648)", status=400)
    request("CheckAvailability(ID=1,ID=2)", status=400)
    raw, _ = request("ReleaseOrder", method="POST", data={"ID": 1}, status=204)
    assert not raw
    request("ReleaseOrder", method="POST", data={"ID": "bad"}, status=400)
    print("OData HTTP integration checks passed")

def main():
    executable = sys.argv[1]
    with tempfile.TemporaryFile() as log:
        proc = subprocess.Popen([executable], stdout=log, stderr=subprocess.STDOUT)
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError("Demo server exited early")
                try:
                    with urllib.request.urlopen(ROOT, timeout=0.5):
                        break
                except (OSError, urllib.error.URLError):
                    time.sleep(0.1)
            else:
                raise RuntimeError("Demo server failed to start")
            run()
            if len(sys.argv) > 2:
                subprocess.run([sys.argv[2]], check=True, timeout=30)
        except BaseException:
            log.seek(0)
            print(log.read().decode(errors="replace"), file=sys.stderr)
            raise
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

if __name__ == "__main__":
    main()
