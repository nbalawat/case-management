"""Remove topics, consumer groups and indices that this project's tests left on Kafka and OpenSearch.

The tests name everything cft + ten hex digits, a prefix the demo (caseforge) and other projects do not use. Only names
of exactly that form are deleted. Tests remove their own; this catches what an interrupted run left.
Usage: sweep_shared.py <kafka host:port> <opensearch host:port>
"""
import re
import sys

from confluent_kafka.admin import AdminClient
from opensearchpy import OpenSearch

MINE = re.compile(r"cft[0-9a-f]{10}[.-]")


def main(kafka: str, search: str) -> None:
    admin = AdminClient({"bootstrap.servers": kafka})
    topics = [t for t in admin.list_topics(timeout=15).topics if MINE.match(t)]
    groups = [g.group_id for g in admin.list_consumer_groups().result(15).valid if MINE.match(g.group_id)]
    for fut in [*(admin.delete_topics(topics).values() if topics else []), *(admin.delete_consumer_groups(groups).values() if groups else [])]:
        fut.result(30)
    client = OpenSearch(f"http://{search}")
    indices = [i for i in client.indices.get(index="cft*") if MINE.match(i)]
    for i in indices:
        client.indices.delete(index=i)
    print(f"Swept test leftovers: {len(topics)} topics, {len(groups)} consumer groups, {len(indices)} indices")


if __name__ == "__main__":
    main(*sys.argv[1:3])
