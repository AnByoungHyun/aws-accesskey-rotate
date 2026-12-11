#!/bin/sh
# Fake rotation output for tests/app/StreamingCheck.swift: four log lines, the last one printed right before exit.
echo "2026-12-10 10:30:00 현재 키 AKIA****0001 Active, 280일 지남(기준 90일)"
echo "2026-12-10 10:30:01 새 키 AKIA****0002 만듦"
echo "2026-12-10 10:30:09 새 키로 접속 확인" >&2
printf "2026-12-10 10:30:12 옛 키 AKIA****0001 비활성화 후 삭제. 교체 완료"
