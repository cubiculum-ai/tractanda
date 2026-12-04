#!/usr/bin/env python3
"""Verify native pairing, extraction, transfer and FTS on two installed test instances.

Use a new private sender singleton and a prepared joining target from managed Setup
in a disposable package-test guest. Both hostnames must resolve only to loopback.
Run as their ordinary OS administrator; invitations are written to mode-0600 files.
"""

import argparse
import base64
import hashlib
import importlib.util
import ipaddress
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

FEATURE = "tractanda.document-doclang.v1"
SUBJECT = "Package verification specimen"
SEARCH_TERM = "Tuesday"


def cli(binary, *arguments):
    return json.loads(subprocess.check_output([binary, *arguments]))


def local_cluster(args, sock, *operation):
    return cli(args.binary, "--no-start", "--socket", sock, "cluster", *operation)


def enroll(args, sender, receiver, code):
    local_cluster(args, sender, "invite", "--hostname", args.sender_host, "--out", code, "--json")
    try:
        local_cluster(
            args, receiver, "join", "--hostname", args.receiver_host, "--code-file", code, "--json"
        )
    finally:
        code.unlink(missing_ok=True)


def enable_doclang(args, sender, receiver, expected_members):
    for node in [sender, receiver]:
        members = local_cluster(args, node, "status", "--json")["canonical"]["personal"][
            "currentMembership"
        ]["members"]
        assert {(member["hostname"], member["replicaID"]) for member in members} == expected_members
    for node in [sender, receiver]:
        while True:
            status = local_cluster(args, node, "features", "--json")
            remote = [member for member in status["members"] if member["observation"] != "local"]
            if len(remote) != 1:
                raise RuntimeError("The fixture must have exactly one remote member")
            peer = remote[0]
            if peer["observation"] == "featureAware":
                if FEATURE not in peer["installed"]:
                    raise RuntimeError("Packaged peer does not support saved DocLang pages")
                break
            if peer["observation"] in ("legacyBaseline", "legacyDocTags"):
                raise RuntimeError("Packaged peer does not support DocLang feature negotiation")
            time.sleep(0.5)
    local_cluster(args, sender, "enable-feature", FEATURE)
    for node in (sender, receiver):
        while FEATURE not in local_cluster(args, node, "features", "--json")["local"]["enabled"]:
            time.sleep(0.5)


def publish(wire, client, data):
    digest = hashlib.sha256(data).hexdigest()
    entry = client.commit(
        wire.intent(
            "create", "sync-specimen", class_id="Item", changes={"subject": wire.text(SUBJECT)}
        )
    )
    item = entry["itemId"]
    begun = client.call(
        "TractandaAttachment/begin",
        {
            "itemID": item,
            "expectedRevisionID": entry["revisionId"],
            "operationID": "sync-original",
            "filename": "source.png",
            "mediaType": "image/png",
            "byteCount": len(data),
            "sha256": digest,
        },
    )
    uid = begun["uploadID"]
    size = min(begun["chunkBytes"], 65536)
    for offset in range(0, len(data), size):
        part = data[offset : offset + size]
        response = client.call(
            "TractandaAttachment/upload",
            {"uploadID": uid, "offset": offset, "data": base64.b64encode(part).decode()},
        )
        assert response["offset"] == offset + len(part)
    while True:
        name, response, _ = client.batch(
            [["TractandaAttachment/finish", {"uploadID": uid}, "finish"]]
        )[0]
        if name == "TractandaAttachment/finish":
            break
        if name != "error" or "attachmentVerifying" not in str(response):
            raise RuntimeError(response)
        time.sleep(0.2)
    aid = begun["attachment"]["attachmentID"]
    job = client.call(
        "TractandaDocumentJob/start",
        {
            "itemID": item,
            "expectedRevisionID": response["revisionID"],
            "attachmentID": aid,
            "operationID": "sync-durable-extraction",
        },
    )
    while job["state"] not in ("completed", "cancelled", "failed", "paused"):
        time.sleep(0.5)
        job = client.call("TractandaDocumentJob/status", {"jobID": job["jobID"]})
    assert job["state"] == "completed" and job["coverage"]["converted"] == 1, job
    return {"itemID": item, "attachmentID": aid, "revisionID": job["committed"]["revisionID"]}


def verify(args, wire):
    data = args.input.read_bytes()
    assert (
        hashlib.sha256(data).hexdigest()
        == "88b7039543b70cfa4e384241b335cac67b6117b83c6eba6500d9b73964b8b68f"
    )
    sender, receiver = args.sender_socket, args.receiver_socket
    for hostname in (args.sender_host, args.receiver_host):
        assert all(
            ipaddress.ip_address(x[4][0]).is_loopback for x in socket.getaddrinfo(hostname, None)
        )
    states = [
        local_cluster(args, node, "status", "--json")["canonical"] for node in (sender, receiver)
    ]
    assert states[0]["storeID"] == states[1]["storeID"]
    assert states[0]["replicaID"] != states[1]["replicaID"]
    pair = {
        "storeID": states[0]["storeID"],
        "source": states[0]["replicaID"],
        "receiver": states[1]["replicaID"],
    }
    memberships = [state["personal"].get("currentMembership") for state in states]
    if not any(memberships):
        with tempfile.TemporaryDirectory(prefix="p26-code-") as tmp:
            enroll(args, sender, receiver, Path(tmp) / "invite")
    elif not all(memberships):
        raise RuntimeError(
            "The pair has an unfinished join; inspect and resume its existing enrollment operation"
        )
    enable_doclang(
        args,
        sender,
        receiver,
        {(args.sender_host, pair["source"]), (args.receiver_host, pair["receiver"])},
    )
    print("Native pair joined and V2 writes enabled.", flush=True)
    send, receive = (wire.Client(sock, timeout=None) for sock in (sender, receiver))
    identity = cli(args.binary, "info", sender)["documentExtraction"]["identity"]
    assert (
        identity["model"] == "ibm-granite/granite-docling-v2-500m-mlx"
        and identity["parser"] == "doclang-v1"
    )
    published = args.output.with_suffix(".published.json")
    if published.exists():
        prior = json.loads(published.read_bytes())
        assert prior["peers"] == pair and prior["identity"] == identity
        ids = prior["document"]
    else:
        ids = publish(wire, send, data)
        write_receipt(published, {"peers": pair, "identity": identity, "document": ids})
    print("Document conversion published; waiting for the saved revision.", flush=True)
    request = dict(ids, pageNumber=1)
    original = send.call("TractandaAttachment/document", request)
    (page,) = original["pages"]
    assert original["identity"] == identity and original["revisionID"] == ids["revisionID"]
    assert page["textSource"] == "docLang" and SEARCH_TERM in page["parsed"]["text"]
    raw = page["parsed"]["rawDocLang"].encode()
    while True:
        method, response, _ = receive.batch(
            [["TractandaAttachment/document", request, "received"]]
        )[0]
        if method == "TractandaAttachment/document":
            break
        if method != "error" or response.get("type") not in (
            "notFound",
            "serviceBusy",
            "attachmentVerifying",
        ):
            raise RuntimeError(response)
        time.sleep(0.5)
    assert response == original, "Revision-pinned saved pages differ"
    for client in (send, receive):
        query = wire.query_arguments({"text": SEARCH_TERM, "limit": 16})
        assert ids["itemID"] in client.call("TractandaItem/query", query)["ids"]
    received = bytearray()
    while True:
        part = receive.call(
            "TractandaAttachment/content", dict(ids, offset=len(received), limit=65536)
        )
        block = base64.b64decode(part["data"], validate=True)
        received.extend(block)
        assert len(received) <= len(data)
        if part["isComplete"]:
            break
        assert block
    assert received == data
    return {
        "source": states[0]["replicaID"],
        "receiver": states[1]["replicaID"],
        "identity": identity,
        **ids,
        "rawDocLangSHA256": hashlib.sha256(raw).hexdigest(),
        "originalSHA256": hashlib.sha256(data).hexdigest(),
        "pinnedPageEqual": True,
        "ftsOnBothNodes": True,
        "enabledFeature": FEATURE,
    }


def write_receipt(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as out:
        json.dump(value, out, indent=2)
        out.write("\n")
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ["binary", "sender-socket", "receiver-socket", "input", "output"]:
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--sender-host", default="source.poc26.invalid")
    parser.add_argument("--receiver-host", default="target.poc26.invalid")
    args = parser.parse_args()
    if (
        os.getuid() == 0
        or args.sender_host == args.receiver_host
        or args.sender_socket == args.receiver_socket
    ):
        parser.error("Use an ordinary guest administrator and two distinct disposable endpoints.")
    if os.environ.get("TRACTANDA_DISPOSABLE_PACKAGE_GUEST") != "1":
        parser.error("Run only in the explicitly marked disposable qualification guest.")
    module = importlib.util.spec_from_file_location(
        "wire_fixture", Path(__file__).with_name("verify-ipc.py")
    )
    wire = importlib.util.module_from_spec(module)
    module.loader.exec_module(wire)
    result = verify(args, wire)
    write_receipt(args.output, result)


if __name__ == "__main__":
    main()
