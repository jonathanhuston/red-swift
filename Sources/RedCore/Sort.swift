/// Red's own sorting algorithms (runtime/sort.reds), ported so that the order of elements that
/// compare equal is the same as upstream's: an unstable Adaptive Symmetry Partition Sort by
/// default and a stable merge sort for `/stable`.
struct RedSort {
    var records: [[Value]]
    /// Sign of the comparison of the records at two positions.
    let cmp: ([Value], [Value]) throws(Signal) -> Int

    @inline(__always)
    private func compare(_ i: Int, _ j: Int) throws(Signal) -> Int { try cmp(records[i], records[j]) }

    @inline(__always)
    private mutating func swap(_ i: Int, _ j: Int) { records.swapAt(i, j) }

    // MARK: Stable

    mutating func mergeSort() throws(Signal) {
        let n = records.count
        if n < 2 { return }
        var src = records
        var dst = records
        var width = 1
        while width < n {
            var lo = 0
            while lo < n {
                let mid = Swift.min(lo + width, n), hi = Swift.min(lo + 2 * width, n)
                var i = lo, j = mid, k = lo
                while i < mid && j < hi {
                    if try cmp(src[i], src[j]) > 0 {
                        dst[k] = src[j]
                        j += 1
                    } else {
                        dst[k] = src[i]
                        i += 1
                    }
                    k += 1
                }
                while i < mid {
                    dst[k] = src[i]
                    i += 1
                    k += 1
                }
                while j < hi {
                    dst[k] = src[j]
                    j += 1
                    k += 1
                }
                lo += 2 * width
            }
            src = dst
            width *= 2
        }
        records = src
    }

    // MARK: Unstable (upstream's qsort)

    mutating func quickSort() throws(Signal) {
        let num = records.count
        if num < 2 { return }
        var order = 0
        var rc = 0
        // the first run
        var i = 1
        while i < num {
            rc = try compare(i - 1, i)
            if rc != 0 {
                if order == 0 {
                    order = rc < 0 ? 1 : -1
                } else if rc * order > 0 {
                    break
                }
            }
            i += 1
        }
        // difference of inversions and orders, sampled
        var dInv = order * i
        var j = i + 1
        while j < num {
            rc = try compare(j - 1, j)
            if rc < 0 { dInv += 1 } else if rc > 0 { dInv -= 1 }
            j += 97
        }
        var pb = i - 1  // last element of the first run
        let d = dInv < 0 ? -dInv : dInv
        if d > num / 512 {
            // partially ordered data: a simplified natural merge sort
            if order * dInv < 0 {
                pb = 0
                order = -order
            }
            let pc = num
            var pj = pb
            while true {
                pj += 10
                var pa = pj - 1
                if pj >= pc { break }
                while pj < pc, order * (try compare(pj - 1, pj)) <= 0 { pj += 1 }
                while pa > pb, order * (try compare(pa - 1, pa)) <= 0 { pa -= 1 }
                if pj - pa < 4 { continue }
                if pb != 0 {
                    var jj = (pj - pa) / 2
                    let m = pb / 4
                    if jj > m { jj = m }
                    var ii = 0
                    while ii < jj {
                        if order * (try compare(pb - ii, pa + ii)) <= 0 { break }
                        ii += 1
                    }
                    if ii >= jj { continue }
                    pb += 1 - ii
                    pa += ii
                }
                if pa != pb {
                    while pa < pj {
                        swap(pb, pa)
                        pb += 1
                        pa += 1
                    }
                } else {
                    pb = pj
                }
                pb -= 1
            }
        }
        let left = pb + 1
        if order == -1 {
            var pc = 0
            while pc < pb {
                swap(pc, pb)
                pc += 1
                pb -= 1
            }
        }
        if left < num { try partitionSort(0, left, num) }
    }

    private mutating func partitionSort(_ base: Int, _ s0: Int, _ num0: Int) throws(Signal) {
        var s = s0, num = num0
        var left = 0, right = 0
        while true {
            if num < 8 {
                // insertion sort on the smallest arrays
                let pc = base + num
                var pb = base + 1
                while pb < pc {
                    var pm = pb
                    while try compare(pm - 1, pm) > 0 {
                        swap(pm - 1, pm)
                        pm -= 1
                        if pm <= base { break }
                    }
                    pb += 1
                }
                return
            }
            let m = s < 0 ? -s : s
            var v: Int, pc: Int, pm: Int
            var pb: Int, pa: Int
            if m <= 2 {
                // place the first, second and last
                v = num < 512 ? num : 63
                pc = base + (v - 1)
                pm = base + 1
                swap(pm, base + v / 2)
                if try compare(base, pm) > 0 { swap(base, pm) }
                if try compare(pm, pc) > 0 {
                    swap(pm, pc)
                    if try compare(base, pm) > 0 { swap(base, pm) }
                }
                left = 1
                right = 1
                pc -= 1
            } else {
                v = m > num / 256 ? num : 16 * m - 1
                if s < 0 {
                    // sorted items on the right end: move them to the left end
                    if v < num {
                        left = m
                        s = -s
                    } else {
                        left = (m + 1) / 2
                        right = m / 2
                    }
                    pb = base + (num - m)
                    for k in 0..<left { swap(base + k, pb + k) }
                    left -= 1
                }
                if s > 0 {
                    pb = base + m
                    pc = base + v
                    if v < num {
                        let skip = num / v
                        var pj = pb
                        pa = pb
                        while pa < pc {
                            swap(pa, pj)
                            pa += 1
                            pj += skip
                        }
                    }
                    var i = m / 2
                    right = i
                    repeat {
                        pb -= 1
                        pc -= 1
                        swap(pb, pc)
                        i -= 1
                    } while i != 0
                    left = (m - 1) / 2
                }
                pm = base + left
                pc = pm + (v - m)
            }
            // fat partition
            pb = pm + 1
            pa = pb
            var rc = 0
            repeat {
                while pb <= pc {
                    rc = try compare(pb, pm)
                    if rc >= 0 { break }
                    pb += 1
                }
                if pb >= pc { break }
                if rc == 0 {
                    if pa != pb { swap(pb, pa) }
                    pa += 1
                    pb += 1
                    continue
                }
                while true {
                    rc = try compare(pc, pm)
                    if !(rc > 0 && pb <= pc) { break }
                    pc -= 1
                }
                if pb >= pc { break }
                swap(pb, pc)
                if rc == 0 {
                    if pa != pb { swap(pb, pa) }
                    pa += 1
                }
                pb += 1
                pc -= 1
            } while pb <= pc
            // move the equal items
            let eq = pa - pm
            let ineq = pb - pa
            if ineq < eq { pa = pm + ineq }
            pc = pb
            while pm < pa {
                pc -= 1
                swap(pc, pm)
                pm += 1
            }
            var vL = pb - base
            if right < v - vL { try partitionSort(pb, -right, v - vL) }
            vL -= eq
            if v < num {
                if left < vL { try partitionSort(base, left, vL) }
                s = v
            } else {
                if left >= vL { return }
                s = left
                num = vL
            }
        }
    }
}
