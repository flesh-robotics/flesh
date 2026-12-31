# Flesh

Flesh is a Blood-native robotics middleware: AI-aware, real-time inside each
robot with isolated critical work, and peer-to-peer over Ethernet and WiFi for
multi-robot systems. It targets three weaknesses of ROS 2: no awareness of AI
workloads, soft real-time when a node runs many callbacks, and heavy DDS
communication.

## Toolchain

- Blood 0.0.28 (pinned, unmodified)
- Clang 16+ (`$BLOOD_CC` may point to it)
- Linux x86-64 or arm64

## Quickstart

```sh
blood check
blood test
```

Design: `docs/superpowers/specs/2026-12-31-flesh-robotics-middleware-design.md`
