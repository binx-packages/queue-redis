# queue_redis

The jobs of BinX's [queue](https://github.com/binx-packages/queue) package, kept in Redis or Valkey, written in BinX.

```sh
binx add github.com/binx-packages/queue
binx add github.com/binx-packages/queue-redis
```

```
import queue
import queue_redis

fn send_receipt(j: queue.Job) -> ! {
  print("receipt for order {j.payload}")
}

fn main() -> ! {
  let s = queue_redis.on_redis("redis://127.0.0.1:6379")?

  queue.push(s, queue.job("send_receipt", "1043").on_queue("emails"))?

  queue.worker(s)
    .handle("send_receipt", send_receipt)
    .serve("emails", 4)
    .run()
}
```

Everything the queue does works the same on this store: delays, priorities, unique jobs, retries with backoff, chains, batches, workflows, rate limits, schedules, pausing, results and progress, the dashboard, and `queue.fake()` in tests. Changing from PostgreSQL or SQLite to Redis is changing the line that makes the store.

## Contents

- [Making the store](#making-the-store)
- [How it keeps jobs](#how-it-keeps-jobs)
- [Clusters, Sentinel and several apps](#clusters-sentinel-and-several-apps)
- [Durability](#durability)
- [Compared with other Redis queues](#compared-with-other-redis-queues)
- [Tests](#tests)
- [License](#license)

## Making the store

| | |
|---|---|
| `queue_redis.on_redis(url)?` | A pool of 8 connections to the server at `url` (as the [redis](https://github.com/binx-packages/redis) package reads it: `redis://`, `rediss://` for TLS, a user and password, a database number). A server that's down fails here, with the redis package's message. `store.close()` closes the pool. |
| `queue_redis.on_redis_with(url, prefix)?` | The same, with every key under a prefix of your own. |
| `queue_redis.store(conn)` | The store on a connection you made and close yourself: a pool, a cluster (`redis.cluster(...)`), Sentinel or a ring. |
| `queue_redis.store_with(conn, prefix)` | The same, with a prefix. |

Workers are woken the moment a job is pushed to one of their queues (pub/sub on `<prefix>:wake`), from any program using the same server and prefix; their timer (`poll_every`) is only a fallback.

## How it keeps jobs

Every change to a job is one Lua script, which Redis runs whole: two workers never take the same job, and a job is never left half moved between states. Scripts are sent by their SHA-1 after the first time. The keys, for a prefix `p`:

| Key | Holds |
|---|---|
| `p:next` | The last id given |
| `p:job:<id>` | A job: a hash with every field the queue keeps |
| `p:ready:<queue>:<priority>` | Waiting jobs of a queue and priority, by when they're due |
| `p:prios:<queue>` | The priorities with jobs waiting, lowest first |
| `p:state:<state>`, `p:all` | Jobs in each state, and every job, by id |
| `p:running`, `p:finished` | Running jobs by when they started (to rescue them), finished ones by when (to prune them) |
| `p:lost` | Dead jobs whose worker stopped in their last try, until a worker sees to what waits for them (a sequence, a batch) |
| `p:held` | Unique keys and the job holding each |
| `p:counts` | Jobs per queue and state |
| `p:kv:<key>`, `p:list:<key>` | Locks, counters, values and lists (for limits, batches, sequences, `on_one_server`), with Redis's own expiry |

A worker takes the due jobs of the lowest priority first, then the earliest due, then the lowest id: the same order as on PostgreSQL and SQLite, with no limit on priorities or ids. Times are Unix milliseconds from the programs' clocks.

## Clusters, Sentinel and several apps

Every key starts with the same hash tag, `{binx-queue}` by default, so all of a script's keys are on one node of a cluster, as Redis requires. A prefix you give gets braces if it has none (`shop` becomes `{shop}`), so it's always one tag. All the queue's keys then live on one node: spread several apps' queues over a cluster by giving each its own prefix.

```
let r = redis.cluster(["redis://10.0.0.1:6379", "redis://10.0.0.2:6379"], 8)?
let jobs = queue_redis.store_with(r, "shop-jobs")
```

Sentinel and rings work the same way, through `redis.sentinel_pool(...)` and `redis.ring(...)`.

## Durability

Redis keeps data in memory and writes it to disk only as configured. A job pushed just before Redis stops can be lost unless it writes every change (`appendonly yes` with `appendfsync everysec` loses at most a second; `always` loses nothing, at a cost). For jobs that must never be lost, or must be pushed in the same transaction as your data, use the PostgreSQL store: the queue's API is the same.

## Compared with other Redis queues

As of December 2026. "Pro" and "Enterprise" are Sidekiq's paid editions; "—" means not built in.

| | queue_redis | Laravel (Redis) | Sidekiq (Ruby) | Asynq (Go) |
|---|---|---|---|---|
| Atomic moves between states (Lua) | ✅ | ✅ | ✅ | ✅ |
| Delays | ✅ | ✅ | ✅ | ✅ |
| Priorities per job | ✅ | — (queues in order) | — (weighted queues) | — (weighted queues) |
| Unique jobs | ✅ | ✅ | Enterprise | ✅ |
| Retries with backoff, dead jobs | ✅ | ✅ | ✅ | ✅ |
| Rescue of jobs whose worker died | ✅ | ✅ | Pro | ✅ |
| Workers woken when a job arrives | ✅ (pub/sub) | ✅ (`block_for`) | ✅ (blocking pop) | — (polls) |
| Redis Cluster | ✅ | ✅ (hash tags) | — | ✅ |
| Chains and batches | ✅ | ✅ | Pro | — |
| Workflows (dependencies) | ✅ | — | — | — |
| Rate limits, without overlapping | ✅ | ✅ | Enterprise | — |
| Results and progress | ✅ | — | — | ✅ |
| Dashboard | ✅ | Horizon | ✅ | Asynqmon |
| The same API on a SQL database | ✅ | ✅ | — | — |

## Tests

```sh
./test.sh            # Redis 7.4 and a cluster of three masters in Docker, 100% coverage required
./test.sh --all      # Redis 6.2, 7.2, 7.4, 8 and Valkey 8, one after the other
```

The store passes the queue's own `queue.check_store`, the same checks every store passes, on a single server and on the cluster, plus two programs' workers sharing jobs (each job runs once), workers woken through pub/sub, prefixes keeping apps apart, and a server that's down.

## License

Apache-2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE).
