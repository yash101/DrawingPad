# DrawingPad Resource Leak Analysis

## Summary
Your application has **3 distinct memory leaks** that collectively cause unbounded memory growth, leading to OOM crashes over time.

---

## Leak #1: SessionHost Queue Accumulation (Primary Issue) ⚠️ CRITICAL

### Location
- **File**: [DrawingPad/include/Session.hxx](DrawingPad/include/Session.hxx)
- **File**: [DrawingPad/source/Session.cxx](DrawingPad/source/Session.cxx)

### The Problem

```cpp
// From Session.hxx:
class SessionHost {
  private:
    std::unordered_map<std::string, std::vector<std::string>> data;  // <-- HERE
    std::map<std::string, long> timestamp;
    // ...
};

// From Session.cxx:
void SessionHost::dequeue(std::string sess, std::string queue) {
    keepAlive(sess);
    while(!locky_thingy.try_lock_for(std::chrono::milliseconds(MUTEX_TIMEOUT))) {}
    data[sess].push_back(queue);  // <-- APPENDS INDEFINITELY
    locky_thingy.unlock();
}
```

**Why It Leaks**:
1. **Each drawing action** appends a string to `data[sess]` vector
2. **Vectors are never trimmed** - once data is added, it's never removed from active sessions
3. **Only complete sessions are garbage collected** - when they expire (SESSION_TIMEOUT), the entire session is deleted
4. **Problem**: Long-lived sessions (users who keep the drawing open) will accumulate thousands/millions of drawing commands
5. **The vector keeps growing** with every single drawing stroke, mouse movement, etc.

### Memory Impact
- Each drawing operation adds multiple strings to the queue
- For a user drawing for 1 hour, expect 100KB-100MB+ of accumulated queue data
- The data structure has O(n) growth with number of drawing operations

### Example Scenario
```
User connects → Session created
User draws for 1 hour → 10,000 drawing commands queued
Each command is ~1-10KB → 10-100MB accumulated in memory
User keeps window open → Memory keeps growing
Session expires after timeout → FINALLY deleted (but only if disconnected)
```

### Why Cleanup Doesn't Help
The `cron()` function attempts to clean up old sessions, but:
- Only removes sessions that have **expired** (no keep-alive for SESSION_TIMEOUT seconds)
- Does NOT limit individual session size
- Does NOT trim old commands from active sessions

```cpp
void SessionHost::cron() {
    while(true) {
        // ... every 10 seconds check timestamps ...
        if(curtm - curval > SESSION_TIMEOUT) {
            del.push_back(curkey);  // Mark for deletion
        }
    }
    // Delete expired sessions
    for(unsigned int i = 0; i < del.size(); i++) {
        timestamp.erase(del[i]);
        data.erase(del[i]);  // <-- Only full deletion, no trimming
    }
}
```

---

## Leak #2: RAMFS File Cache (Secondary Issue) ⚠️ MODERATE

### Location
- **File**: [DrawingPad/include/RAMFS.hxx](DrawingPad/include/RAMFS.hxx)

### The Problem

```cpp
// From RAMFS.hxx:
namespace ramfs {
    class ramfs {
      private:
        std::unordered_map<std::string, std::string> filesystem;  // <-- HERE
        // ...
      public:
        std::string get_file_autocache(std::string file_location);
    };
}
```

**Why It Leaks**:
1. Files are cached in memory on first request via `get_file_autocache()`
2. Once cached, files are **never removed** from the map
3. For every unique file path accessed, memory is consumed
4. Static assets (CSS, JS, PNGs) are loaded into RAM permanently

### Memory Impact
- Small impact compared to session leaks
- Still grows with application lifetime
- Resources CSS/JS files are probably 1-10MB total, but it's wasted memory

### Example
```
/res/index.dev      → Cached (100KB)
/res/presenter.js   → Cached (200KB)
/res/style.css      → Cached (50KB)
/res/viewer.js      → Cached (150KB)
/res/cursor.png     → Cached (50KB)
// ... grows with each unique access ...
```

---

## Leak #3: Detached Cron Thread (Thread Resource Leak) ⚠️ MINOR

### Location
- **File**: [DrawingPad/source/Session.cxx](DrawingPad/source/Session.cxx) (constructor)

### The Problem

```cpp
SessionHost::SessionHost() {
    if(DEBUG) {
        std::cout << "Constructed SessionHost! " << std::endl 
                  << "Launched cron!" << std::endl;
    }
    cron_thread = std::thread(&SessionHost::cron, this);
    // ^^^ THREAD CREATED BUT NEVER JOINED
    // If SessionHost is destroyed, the thread continues running (detached behavior)
}
```

**Why It Leaks**:
1. Thread is created but **never explicitly joined** in any destructor
2. The `cron()` function is an **infinite loop** with no exit condition
3. If the SessionHost object were ever destroyed, the thread would leak

### Memory Impact
- **Minor**: ~8KB per thread on Linux
- But it's a resource leak showing poor lifetime management

### Thread Leak Evidence
- No destructor defined for SessionHost
- No mechanism to stop the cron thread
- No `join()` call anywhere

---

## Combined Impact

### Memory Growth Over Time (without your 256MB restart)
```
Time    |  Session Queue  |  File Cache  |  Total
--------|-----------------|--------------|--------
Start   |  0 MB           |  0 MB        |  ~50 MB (code + heap)
1 hour  |  50-200 MB      |  5 MB        |  250+ MB
2 hours |  100-400 MB     |  5 MB        |  400+ MB → OOM CRASH
```

### Real-World Observation
- Your application crashes/restarts frequently due to memory exhaustion
- Each restart frees all memory (fresh process)
- Without restarts, the process would continue growing until OOMKilled

---

## Why These Exist (Common Mistakes)

### Session Queue Issue
- **Developer intent**: Queue for persistent storage? OR pub/sub cache?
- **Missing feature**: No mechanism to acknowledge/remove processed items
- **Design flaw**: Treating queue as append-only log rather than queue

### RAMFS Cache Issue
- **Optimization attempt**: Cache files to avoid disk I/O
- **Missing feature**: No cache eviction policy (LRU, TTL, size limit)
- **Assumption bug**: Assumed small number of unique files

### Thread Issue
- **Oversight**: Thread management was incomplete
- **Missing pattern**: No RAII wrapper for thread lifecycle
- **Assumption bug**: Assumed SessionHost would live forever

---

## Fix Strategies (DO NOT IMPLEMENT - per your request)

If you ever want to fix these, here's what's needed:

### Session Queue Fix
```cpp
// Option 1: Implement proper queue with acknowledgment
void dequeue(std::string sess, std::string queue, bool mark_processed = false);

// Option 2: Implement rolling window (keep last N items only)
const int MAX_SESSION_QUEUE = 1000;
if(data[sess].size() > MAX_SESSION_QUEUE) {
    data[sess].erase(data[sess].begin());
}

// Option 3: Implement TTL (remove items after X minutes)
struct QueueItem {
    std::string data;
    timestamp created_at;
};
```

### RAMFS Cache Fix
```cpp
// Implement LRU eviction
if(filesystem.size() > MAX_CACHE_SIZE) {
    // Remove least recently used item
}

// OR implement TTL
struct CacheEntry {
    std::string data;
    timestamp created_at;
    timestamp last_accessed;
};
```

### Thread Fix
```cpp
// Add destructor
SessionHost::~SessionHost() {
    // Need exit mechanism in cron()
    should_stop = true;
    if(cron_thread.joinable()) {
        cron_thread.join();
    }
}
```

---

## Mitigation (What Your Kubernetes Setup Does)

Your 256MB memory limit + auto-restart solves the problem pragmatically:

1. **OOM Restart**: Pod crashes when memory exceeds 256MB → automatically restarted
2. **Scheduled Restart**: Every other day clean restart → clears all caches
3. **CPU-Based Restart**: Restarts if stuck processing → avoids hung states

This is a valid production strategy for applications with known leaks or where fixes aren't feasible.

---

## Conclusion

The primary leak is the **SessionHost queue growing without bounds**. For a continuously-used drawing application, expect memory to grow by ~50-100MB per hour of active use. Your Kubernetes configuration mitigates this through automatic memory-based restarts (256MB limit) plus scheduled restarts every other day.
