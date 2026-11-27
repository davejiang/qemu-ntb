// SPDX-License-Identifier: GPL-2.0-only
/*
 * qntb_dmatest: adversarial test of the qntb DMA engine (SPEC §9).
 *
 * Loopback setup: both ends of one ntbd are attached to this VM and this
 * module binds both PCI functions instead of ntb_hw_qntb. End A issues
 * descriptors, end B provides the inbound window. Each case programs the
 * registers directly and checks the result against the spec. Results are
 * printed as "qntb_dmatest: PASS|FAIL <case>" and a final summary line.
 *
 * The last group writes through A's MW BAR with the CPU (SPEC §7) and
 * closes the window in several ways while another CPU keeps writing: after
 * the close has taken effect, B's memory must not change. With the QEMU
 * device's fast MW path these stores go straight to B's RAM, so this is the
 * isolation test for that path too.
 */
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/io-64-nonatomic-lo-hi.h>
#include <linux/kthread.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/sizes.h>

#include "qntb_hw.h"

/*
 * The constants come from the same header as ntbd; pin the key ones to the
 * literal values in docs/SPEC.md so a wrong header can't pass on both sides.
 */
static_assert(QNTB_MAGIC == 0x42544E51 && QNTB_REG_LINK_STATUS == 0x014);
static_assert(QNTB_REG_EVENT_STATUS == 0x018 && QNTB_REG_DEV_STATUS == 0x00C);
static_assert(QNTB_REG_MW_BASE == 0x100 && QNTB_MW_XLAT_CTRL == 0x28 &&
	      QNTB_MW_XLAT_STATUS == 0x2C && QNTB_MW_XLAT_ADDR == 0x18);
static_assert(QNTB_REG_DMA_BASE == 0x200 && QNTB_DMA_HEAD == 0x10 &&
	      QNTB_DMA_TAIL == 0x14 && QNTB_DMA_STATUS == 0x18 &&
	      QNTB_DMA_ERR_INFO == 0x1C && QNTB_DMA_CTRL == 0x0C);
static_assert(QNTB_EVT_DMA_DONE == 4 && QNTB_EVT_DMA_ERR == 8);

#define NDESC		16
#define BUF_SIZE	SZ_1M
#define BIG_SIZE	SZ_4M

struct hw_desc {
	__le64 src;
	__le64 dst;
	__le32 len;
	__le16 flags;
	u8 src_mw;
	u8 dst_mw;
	__le32 status;
	__le32 rsvd;
} __packed;

#define F_IRQ		BIT(0)
#define F_SRC_MW	BIT(1)
#define F_DST_MW	BIT(2)

struct end {
	struct pci_dev *pdev;
	void __iomem *regs;
};

static struct end ends[2];
static int nends;
static int passes, fails;

/* A's DMA buffers */
static struct hw_desc *ring;
static dma_addr_t ring_dma;
static u8 *src, *dst, *win;
static dma_addr_t src_dma, dst_dma, win_dma;
static u32 head;

#define A (&ends[0])
#define B (&ends[1])
#define CH(off) (QNTB_REG_DMA_BASE + (off))

static u32 rd(struct end *e, u32 off) { return ioread32(e->regs + off); }
static void wr(struct end *e, u32 off, u32 v) { iowrite32(v, e->regs + off); }
static void barrier_rd(struct end *e) { rd(e, QNTB_REG_MAGIC); }

#define CHECK(cond, name, fmt, ...) do {					\
	if (cond) { passes++; pr_info("qntb_dmatest: PASS %s\n", name); }	\
	else { fails++; pr_info("qntb_dmatest: FAIL %s: " fmt "\n", name, ##__VA_ARGS__); } \
} while (0)

static void chan_restart(u32 ring_size)
{
	wr(A, CH(QNTB_DMA_CTRL), 2);			/* RESET */
	wr(A, CH(QNTB_DMA_RING_BASE), lower_32_bits(ring_dma));
	wr(A, CH(QNTB_DMA_RING_BASE) + 4, upper_32_bits(ring_dma));
	wr(A, CH(QNTB_DMA_RING_SIZE), ring_size);
	wr(A, CH(QNTB_DMA_CTRL), 1);			/* ENABLE */
	barrier_rd(A);
	head = 0;
}

/* Wait until the channel is idle or stopped. Returns ERR_INFO (0 = ok). */
static u32 chan_wait(void)
{
	unsigned long end = jiffies + 5 * HZ;
	u32 st;

	do {
		st = rd(A, CH(QNTB_DMA_STATUS));
		if (st & 2)
			return rd(A, CH(QNTB_DMA_ERR_INFO));
		if (st & 1)
			return 0;
		usleep_range(50, 100);
	} while (time_before(jiffies, end));
	return 0xdead;
}

/* Put one descriptor in the ring, ring the doorbell, wait. */
static u32 submit(u64 s, u64 d, u32 len, u16 flags, u8 smw, u8 dmw,
		  struct hw_desc **slot)
{
	struct hw_desc *h = &ring[head % NDESC];

	h->src = cpu_to_le64(s);
	h->dst = cpu_to_le64(d);
	h->len = cpu_to_le32(len);
	h->flags = cpu_to_le16(flags);
	h->src_mw = smw;
	h->dst_mw = dmw;
	h->status = 0;
	h->rsvd = 0;
	if (slot)
		*slot = h;
	head++;
	wmb();
	wr(A, CH(QNTB_DMA_HEAD), head);
	return chan_wait();
}

static void expect_err(const char *name, u32 want, u64 s, u64 d, u32 len,
		       u16 flags, u8 smw, u8 dmw)
{
	struct hw_desc *slot;
	u32 err = submit(s, d, len, flags, smw, dmw, &slot);
	u32 status = le32_to_cpu(READ_ONCE(slot->status));
	u32 tail = rd(A, CH(QNTB_DMA_TAIL));
	bool status_ok = want == 0 ? status == 1 :
			 (want <= 4 ? status == 2 : status == 0);

	u32 ctrl = rd(A, CH(QNTB_DMA_CTRL));
	u32 ev = rd(A, QNTB_REG_EVENT_STATUS);
	bool ev_ok = want ? (ev & QNTB_EVT_DMA_ERR) :
		     (!(flags & F_IRQ) || (ev & QNTB_EVT_DMA_DONE));

	CHECK(err == want && status_ok && (want ? tail == head - 1 : tail == head) &&
	      (ctrl & 1) && ev_ok,
	      name, "err %u (want %u), status %u, tail %u head %u, ctrl %u, events %#x",
	      err, want, status, tail, head, ctrl, ev);
	wr(A, QNTB_REG_EVENT_STATUS, ~0U);
	if (err)
		chan_restart(NDESC);
}

static int setup_window(u64 size)
{
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_CTRL, 0);
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_ADDR, lower_32_bits(win_dma));
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_ADDR + 4, upper_32_bits(win_dma));
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_SIZE, lower_32_bits(size));
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_SIZE + 4, upper_32_bits(size));
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_CTRL, 1);
	return (rd(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_STATUS) & 1) ? 0 : -EIO;
}

static int link_up(void)
{
	unsigned long end = jiffies + 3 * HZ;

	wr(A, QNTB_REG_LINK_CTRL, 1);
	wr(B, QNTB_REG_LINK_CTRL, 1);
	while (!(rd(A, QNTB_REG_LINK_STATUS) & QNTB_LINK_UP)) {
		if (time_after(jiffies, end))
			return -ETIMEDOUT;
		msleep(10);
	}
	return 0;
}

/* Post one descriptor without waiting. Returns the slot. */
static struct hw_desc *post(u64 s, u64 d, u32 len, u16 flags, u8 smw, u8 dmw)
{
	struct hw_desc *h = &ring[head % NDESC];

	h->src = cpu_to_le64(s);
	h->dst = cpu_to_le64(d);
	h->len = cpu_to_le32(len);
	h->flags = cpu_to_le16(flags);
	h->src_mw = smw;
	h->dst_mw = dmw;
	h->status = 0;
	h->rsvd = 0;
	head++;
	wmb();
	wr(A, CH(QNTB_DMA_HEAD), head);
	return h;
}

/* Spin until @p[0] changes from 0 (copy started); false on timeout. */
static bool wait_started(volatile u8 *p)
{
	int i;

	for (i = 0; i < 200000; i++) {
		if (READ_ONCE(p[0]))
			return true;
		cpu_relax();
	}
	return false;
}

/*
 * Register latency of end B while end A copies (SPEC §9.4). Several 4 MiB
 * copies are queued so that a fast engine is still busy for a few samples.
 */
#define LAT_COPIES	8
static void test_latency(dma_addr_t s, dma_addr_t d)
{
	s64 worst = 0;
	int busy = 0, i;

	for (i = 0; i < LAT_COPIES; i++)
		post(s, d, BIG_SIZE, 0, 0, 0);
	for (i = 0; i < 10000; i++) {
		ktime_t t0;
		s64 us;

		if (rd(A, CH(QNTB_DMA_STATUS)) & 3)
			break;			/* idle or error: copy over */
		t0 = ktime_get();
		barrier_rd(B);
		us = ktime_us_delta(ktime_get(), t0);
		worst = max(worst, us);
		busy++;
	}
	CHECK(chan_wait() == 0, "4 MiB copy completes", "err %u", rd(A, CH(QNTB_DMA_ERR_INFO)));
	pr_info("qntb_dmatest: B read latency during A's %d x 4 MiB copies: %d samples, worst %lld us\n",
		LAT_COPIES, busy, worst);
	CHECK(busy >= 3, "latency sampled during DMA", "only %d samples while busy", busy);
	CHECK(worst < 50000, "other end latency during DMA", "worst %lld us", worst);
}

/*
 * HEAD rewind while a descriptor is in flight (SPEC §9.5, P4 review B1):
 * once the copy has visibly started, writing HEAD = TAIL must be refused
 * with error 6, leave TAIL and HEAD alone and write no status.
 */
static void test_rewind(dma_addr_t s, u8 *d, dma_addr_t d_dma)
{
	int attempt;

	for (attempt = 0; attempt < 8; attempt++) {
		u32 tail0 = rd(A, CH(QNTB_DMA_TAIL)), err, tail, hreg;
		struct hw_desc *slot;
		bool mid;

		memset(d, 0, BIG_SIZE);
		wmb();
		slot = post(s, d_dma, BIG_SIZE, 0, 0, 0);
		if (!wait_started(d)) {
			CHECK(0, "HEAD rewind in flight", "copy never started");
			chan_restart(NDESC);
			return;
		}
		mid = !READ_ONCE(d[BIG_SIZE - 1]);
		wr(A, CH(QNTB_DMA_HEAD), tail0);
		err = chan_wait();
		tail = rd(A, CH(QNTB_DMA_TAIL));
		hreg = rd(A, CH(QNTB_DMA_HEAD));
		if (!mid || err == 0) {
			chan_restart(NDESC);
			continue;		/* finished before the rewind: retry */
		}
		CHECK(err == 6 && tail == tail0 && hreg == tail0 + 1 &&
		      le32_to_cpu(slot->status) == 0,
		      "HEAD rewind in flight refused",
		      "err %u tail %u->%u head %u status %u", err, tail0, tail, hreg,
		      le32_to_cpu(slot->status));
		pr_info("qntb_dmatest: HEAD rewind caught in flight on attempt %d\n", attempt + 1);
		chan_restart(NDESC);
		return;
	}
	CHECK(0, "HEAD rewind in flight refused", "never caught a copy in flight");
}

/*
 * Peer closes its window while A copies 4 MiB into it (SPEC §7.2, §9.4):
 * the descriptor fails with error 3 and nothing is written after the close.
 */
static void test_teardown(dma_addr_t s, u8 *w, dma_addr_t w_dma)
{
	u32 b = QNTB_REG_MW_BASE;
	int attempt;

	for (attempt = 0; attempt < 8; attempt++) {
		struct hw_desc *slot;
		size_t reached;
		bool mid, changed;
		u32 err;

		memset(w, 0, BIG_SIZE);
		wmb();
		wr(B, b + QNTB_MW_XLAT_CTRL, 0);
		wr(B, b + QNTB_MW_XLAT_ADDR, lower_32_bits(w_dma));
		wr(B, b + QNTB_MW_XLAT_ADDR + 4, upper_32_bits(w_dma));
		wr(B, b + QNTB_MW_XLAT_SIZE, BIG_SIZE);
		wr(B, b + QNTB_MW_XLAT_SIZE + 4, 0);
		wr(B, b + QNTB_MW_XLAT_CTRL, 1);
		if (!(rd(B, b + QNTB_MW_XLAT_STATUS) & 1)) {
			CHECK(0, "teardown window", "4 MiB XLAT rejected");
			return;
		}
		slot = post(s, 0, BIG_SIZE, F_DST_MW, 0, 0);
		if (!wait_started(w)) {
			CHECK(0, "peer teardown mid-descriptor", "copy never started");
			chan_restart(NDESC);
			return;
		}
		mid = !READ_ONCE(w[BIG_SIZE - 1]);
		wr(B, b + QNTB_MW_XLAT_CTRL, 0);
		barrier_rd(B);			/* §4: close has taken effect */
		/*
		 * Snapshot of how far the copy got when the close took effect.
		 * After that, B's memory must not change at all (SPEC §7.2).
		 */
		reached = 0;
		while (reached < BIG_SIZE && READ_ONCE(w[reached]))
			reached += SZ_4K;
		err = chan_wait();
		msleep(100);
		if (!mid || err == 0) {
			chan_restart(NDESC);
			continue;
		}
		changed = memchr_inv(w + reached, 0, BIG_SIZE - reached) != NULL;
		CHECK(err == 3 && le32_to_cpu(slot->status) == 2 && !changed,
		      "peer teardown mid-descriptor", "err %u status %u, %s after close (reached %zu)",
		      err, le32_to_cpu(slot->status), changed ? "WRITTEN" : "clean", reached);
		pr_info("qntb_dmatest: teardown: copy had reached %zu of %u bytes at close\n",
			reached, BIG_SIZE);
		pr_info("qntb_dmatest: window closed mid-copy on attempt %d\n", attempt + 1);
		chan_restart(NDESC);
		setup_window(BUF_SIZE);
		return;
	}
	CHECK(0, "peer teardown mid-descriptor", "never caught a copy in flight");
	setup_window(BUF_SIZE);
}

static uint min_cpu_mbps;
module_param(min_cpu_mbps, uint, 0444);
MODULE_PARM_DESC(min_cpu_mbps, "fail if CPU writes through the MW are slower (MB/s)");

static void __iomem *mw0;
static u32 *snap;

/* Keeps storing nonzero values all over the first BUF_SIZE of MW0. */
static int writer_fn(void *arg)
{
	u32 v = 1, off = 0;

	while (!kthread_should_stop()) {
		iowrite32(v++ | 1, mw0 + off);
		off = (off + 64) % BUF_SIZE;
		if (!(off % SZ_64K))
			cond_resched();
	}
	return 0;
}

/* CPU write rate through MW0 until B sees the last word. */
static void test_cpu_rate(void)
{
	u32 *w = (u32 *)win;
	u32 mark = 0x600df00d;
	unsigned long end;
	ktime_t t0;
	u64 ns, mbps;

	memset(win, 0, BUF_SIZE);
	memset(src, 0x3c, BUF_SIZE);
	wmb();
	t0 = ktime_get();
	memcpy_toio(mw0, src, BUF_SIZE - 4);
	iowrite32(mark, mw0 + BUF_SIZE - 4);
	end = jiffies + 10 * HZ;
	while (READ_ONCE(w[BUF_SIZE / 4 - 1]) != mark && time_before(jiffies, end))
		cpu_relax();
	ns = ktime_to_ns(ktime_sub(ktime_get(), t0));
	mbps = ns ? (u64)BUF_SIZE * 1000 / ns : 0;
	pr_info("qntb_dmatest: CPU writes through MW0: %llu KB/s\n",
		ns ? (u64)BUF_SIZE * 1000000 / ns : 0);
	CHECK(w[BUF_SIZE / 4 - 1] == mark && !memchr_inv(win, 0x3c, BUF_SIZE - 4),
	      "CPU write data", "mismatch");
	if (min_cpu_mbps)
		CHECK(mbps >= min_cpu_mbps, "CPU write rate",
		      "%llu MB/s, want at least %u", mbps, min_cpu_mbps);
}

enum close_how { CLOSE_XLAT, CLOSE_SENDER_LINK, CLOSE_TARGET_BME, CLOSE_TARGET_RESET };

/*
 * A writes all the time from another CPU; @how closes the path, and from
 * the moment the barrier read returns, B's memory must stay as it was.
 */
static void test_close_while_writing(enum close_how how, const char *name)
{
	struct task_struct *t;
	bool arrived, changed;
	u32 rdv;

	memset(win, 0, BUF_SIZE);
	wmb();
	t = kthread_run(writer_fn, NULL, "qntb_writer");
	if (IS_ERR(t)) {
		CHECK(0, name, "no writer thread");
		return;
	}
	msleep(50);
	arrived = memchr_inv(win, 0, BUF_SIZE) != NULL;

	switch (how) {
	case CLOSE_XLAT:
		wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_CTRL, 0);
		barrier_rd(B);
		break;
	case CLOSE_SENDER_LINK:
		wr(A, QNTB_REG_LINK_CTRL, 0);
		barrier_rd(A);
		break;
	case CLOSE_TARGET_BME:
		pci_clear_master(B->pdev);
		barrier_rd(B);
		break;
	case CLOSE_TARGET_RESET:
		wr(B, QNTB_REG_RESET, QNTB_RESET_KEY);
		barrier_rd(B);
		break;
	}
	memcpy(snap, win, BUF_SIZE);
	msleep(100);
	changed = memcmp(snap, win, BUF_SIZE) != 0;
	rdv = ioread32(mw0);
	kthread_stop(t);

	CHECK(arrived && !changed, name, "%s, %s after the close",
	      arrived ? "writes arrived" : "NO WRITES ARRIVED",
	      changed ? "MEMORY CHANGED" : "unchanged");
	if (how == CLOSE_XLAT || how == CLOSE_SENDER_LINK)
		CHECK(rdv == ~0U, "MW read after close", "%#x", rdv);

	/* back to an open window */
	if (how == CLOSE_TARGET_BME)
		pci_set_master(B->pdev);
	if (how == CLOSE_SENDER_LINK || how == CLOSE_TARGET_RESET)
		link_up();
	setup_window(BUF_SIZE);
}

static void test_cpu_window(void)
{
	mw0 = pci_iomap_wc(A->pdev, 2, 0);
	snap = kvmalloc(BUF_SIZE, GFP_KERNEL);
	if (!mw0 || !snap) {
		CHECK(0, "CPU window tests", "no mapping or memory");
		goto out;
	}
	if (setup_window(BUF_SIZE) || link_up()) {
		CHECK(0, "CPU window tests", "window or link");
		goto out;
	}
	msleep(20);
	test_cpu_rate();
	test_close_while_writing(CLOSE_XLAT, "close XLAT while A writes");
	test_close_while_writing(CLOSE_SENDER_LINK, "A link down while A writes");
	test_close_while_writing(CLOSE_TARGET_BME, "B BME=0 while A writes");
	test_close_while_writing(CLOSE_TARGET_RESET, "B reset while A writes");
	test_cpu_rate();		/* the path works again afterwards */
out:
	kvfree(snap);
	if (mw0)
		pci_iounmap(A->pdev, mw0);
}

static atomic_t db_irqs;

static irqreturn_t db_isr(int irq, void *data)
{
	atomic_inc(&db_irqs);
	return IRQ_HANDLED;
}

/* Doorbell interrupts B gets for one way of ringing bits 0 and 32. */
static int db_ring_count(bool one_write)
{
	u64 bits = BIT_ULL(0) | BIT_ULL(32);

	wr(B, QNTB_REG_DB_STATUS, ~0U);
	wr(B, QNTB_REG_DB_STATUS + 4, ~0U);
	barrier_rd(B);
	atomic_set(&db_irqs, 0);
	if (one_write) {
		writeq(bits, A->regs + QNTB_REG_PEER_DB_SET);
	} else {
		wr(A, QNTB_REG_PEER_DB_SET, lower_32_bits(bits));
		barrier_rd(A);
		msleep(20);		/* two separate events, not coalesced */
		wr(A, QNTB_REG_PEER_DB_SET + 4, upper_32_bits(bits));
	}
	barrier_rd(A);
	msleep(50);
	return atomic_read(&db_irqs);
}

/*
 * SPEC §5.1: an 8-byte doorbell write is one write, so it raises one
 * interrupt per vector. Bits 0 and 32 share vector QNTB_VEC_DB_FIRST (with
 * 4 doorbell vectors); two separate 32-bit writes raise it twice, which
 * shows the count works. (A device that split the 8-byte write could still
 * get away with one interrupt now and then, when the two halves arrive
 * close enough together to be coalesced.)
 */
static void test_db64(void)
{
	struct pci_dev *pdev = B->pdev;
	int irq, one, two;

	if (!rd(A, QNTB_REG_DB_VALID + 4) || rd(B, QNTB_REG_DB_VEC_COUNT) != 4) {
		pr_info("qntb_dmatest: SKIP 64-bit doorbell (needs doorbells=64, db-vectors=4)\n");
		return;
	}
	if (pci_alloc_irq_vectors(pdev, 2, 2, PCI_IRQ_MSIX) != 2) {
		CHECK(0, "64-bit doorbell", "no MSI-X");
		return;
	}
	irq = pci_irq_vector(pdev, QNTB_VEC_DB_FIRST);
	if (request_irq(irq, db_isr, 0, "qntb_dmatest-db", NULL)) {
		CHECK(0, "64-bit doorbell", "request_irq");
		pci_free_irq_vectors(pdev);
		return;
	}
	wr(B, QNTB_REG_DB_MASK_CLR, ~0U);
	wr(B, QNTB_REG_DB_MASK_CLR + 4, ~0U);
	one = db_ring_count(true);
	two = db_ring_count(false);
	CHECK(one == 1, "64-bit doorbell write is one write", "%d interrupts", one);
	CHECK(two == 2, "two 32-bit doorbell writes are two", "%d interrupts", two);
	CHECK(rd(B, QNTB_REG_DB_STATUS) == 1 && rd(B, QNTB_REG_DB_STATUS + 4) == 1,
	      "64-bit doorbell status", "%#x %#x", rd(B, QNTB_REG_DB_STATUS),
	      rd(B, QNTB_REG_DB_STATUS + 4));
	wr(B, QNTB_REG_DB_MASK_SET, ~0U);
	wr(B, QNTB_REG_DB_MASK_SET + 4, ~0U);
	barrier_rd(B);
	free_irq(irq, NULL);
	pci_free_irq_vectors(pdev);
}

static void run_tests(void)
{
	struct device *dev = &A->pdev->dev;
	u8 *big_src, *big_dst, *big_win;
	dma_addr_t big_src_dma, big_dst_dma, big_win_dma;
	int i;

	for (i = 0; i < 2; i++) {
		wr(&ends[i], QNTB_REG_RESET, QNTB_RESET_KEY);
		barrier_rd(&ends[i]);
	}
	CHECK(rd(A, QNTB_REG_FEATURES) & QNTB_FEAT_DMA, "FEATURES.DMA", "missing");
	CHECK(setup_window(BUF_SIZE) == 0, "B window", "XLAT rejected");
	CHECK(link_up() == 0, "link up", "timeout");
	chan_restart(NDESC);

	/* Normal paths */
	for (i = 0; i < SZ_64K; i++)
		src[i] = i * 7 + 3;
	memset(win, 0, BUF_SIZE);
	expect_err("local->MW copy", 0, src_dma, 4096, SZ_64K, F_IRQ | F_DST_MW, 0, 0);
	CHECK(!memcmp(win + 4096, src, SZ_64K), "local->MW data", "mismatch");
	memset(dst, 0, SZ_64K);
	expect_err("MW->local copy", 0, 4096, dst_dma, SZ_64K, F_SRC_MW, 0, 0);
	CHECK(!memcmp(dst, src, SZ_64K), "MW->local data", "mismatch");
	memset(dst, 0, 100);
	expect_err("local->local 1 byte granularity", 0, src_dma + 1, dst_dma + 3, 97, 0, 0, 0);
	CHECK(!memcmp(dst + 3, src + 1, 97), "local->local data", "mismatch");

	/* Error 1: invalid descriptor */
	expect_err("err1 reserved flag", 1, src_dma, dst_dma, 64, BIT(7), 0, 0);
	expect_err("err1 len 0", 1, src_dma, dst_dma, 0, 0, 0, 0);
	expect_err("err1 len > 16 MiB", 1, src_dma, dst_dma, SZ_16M + 1, 0, 0, 0);
	expect_err("err1 MW->MW", 1, 0, 0, 64, F_SRC_MW | F_DST_MW, 0, 0);
	expect_err("err1 bad MW index", 1, src_dma, 0, 64, F_DST_MW, 0, 9);

	/* Error 2: local address not usable */
	expect_err("err2 unmapped local", 2, src_dma, 0xfff0000000ULL, 64, 0, 0, 0);
	expect_err("err2 own BAR0", 2, src_dma, pci_resource_start(A->pdev, 0), 64, 0, 0, 0);
	expect_err("err2 own MW BAR", 2, src_dma, pci_resource_start(A->pdev, 2), 64, 0, 0, 0);
	expect_err("err2 address wraps", 2, src_dma, ~0ULL - 8, 64, 0, 0, 0);

	/* Error 3: outside the peer's window, window closed */
	expect_err("err3 beyond window", 3, src_dma, BUF_SIZE - 16, 64, F_DST_MW, 0, 0);
	wr(B, QNTB_REG_MW_BASE + QNTB_MW_XLAT_CTRL, 0);
	barrier_rd(B);
	expect_err("err3 window closed", 3, src_dma, 0, 64, F_DST_MW, 0, 0);
	setup_window(BUF_SIZE);

	/* Error 4: link down */
	wr(B, QNTB_REG_LINK_CTRL, 0);
	barrier_rd(B);
	wr(A, QNTB_REG_DEV_STATUS, ~0U);
	expect_err("err4 link down", 4, src_dma, 0, 64, F_DST_MW, 0, 0);
	CHECK(rd(A, QNTB_REG_DEV_STATUS) & QNTB_DEV_PEER_DROP, "err4 sender PEER_DROP",
	      "DEV_STATUS %#x", rd(A, QNTB_REG_DEV_STATUS));
	msleep(150);	/* §6.1: link stays down >= 100 ms */
	CHECK(link_up() == 0, "link up again", "timeout");

	/* Error 5: ring not readable */
	wr(A, CH(QNTB_DMA_CTRL), 2);
	wr(A, CH(QNTB_DMA_RING_BASE), 0);
	wr(A, CH(QNTB_DMA_RING_BASE) + 4, 0xff);	/* 0xff00000000: no RAM */
	wr(A, CH(QNTB_DMA_RING_SIZE), NDESC);
	wr(A, CH(QNTB_DMA_CTRL), 1);
	wr(A, CH(QNTB_DMA_HEAD), 1);
	CHECK(chan_wait() == 5, "err5 ring unreadable", "err %u", rd(A, CH(QNTB_DMA_ERR_INFO)));
	chan_restart(NDESC);

	/* Error 6: HEAD too far ahead; value not stored (HEAD is nonzero first) */
	expect_err("good copy before err6", 0, src_dma, dst_dma, 64, 0, 0, 0);
	wr(A, CH(QNTB_DMA_HEAD), head + NDESC + 1);
	CHECK(chan_wait() == 6 && rd(A, CH(QNTB_DMA_HEAD)) == head &&
	      rd(A, CH(QNTB_DMA_TAIL)) == head, "err6 HEAD > TAIL+size",
	      "err %u head %u (want %u)", rd(A, CH(QNTB_DMA_ERR_INFO)),
	      rd(A, CH(QNTB_DMA_HEAD)), head);
	chan_restart(NDESC);

	/* Error 7: bus mastering off; no status write */
	{
		struct hw_desc *slot;
		u32 err;

		pci_clear_master(A->pdev);
		err = submit(src_dma, dst_dma, 64, 0, 0, 0, &slot);
		CHECK(err == 7 && le32_to_cpu(slot->status) == 0, "err7 BME=0",
		      "err %u status %u", err, le32_to_cpu(slot->status));
		pci_set_master(A->pdev);
		chan_restart(NDESC);
	}

	/* Error 8: bad ring configuration at ENABLE */
	wr(A, CH(QNTB_DMA_CTRL), 2);
	wr(A, CH(QNTB_DMA_RING_SIZE), 3);
	wr(A, CH(QNTB_DMA_CTRL), 1);
	CHECK(rd(A, CH(QNTB_DMA_ERR_INFO)) == 8 && !(rd(A, CH(QNTB_DMA_CTRL)) & 1),
	      "err8 ring size 3", "err %u ctrl %u", rd(A, CH(QNTB_DMA_ERR_INFO)),
	      rd(A, CH(QNTB_DMA_CTRL)));
	chan_restart(NDESC);

	/* SPEC §4: sub-32-bit access reads all ones and sets BAD_ACCESS */
	wr(A, QNTB_REG_DEV_STATUS, ~0U);
	CHECK(ioread16(A->regs + QNTB_REG_MAGIC) == 0xffff &&
	      ioread8(A->regs + QNTB_REG_VERSION) == 0xff &&
	      (rd(A, QNTB_REG_DEV_STATUS) & QNTB_DEV_BAD_ACCESS),
	      "BAR0 8/16-bit access", "DEV_STATUS %#x", rd(A, QNTB_REG_DEV_STATUS));
	wr(A, QNTB_REG_DEV_STATUS, ~0U);
	CHECK(rd(A, 0x3ffc) == 0 && !(rd(A, QNTB_REG_DEV_STATUS) & QNTB_DEV_BAD_ACCESS),
	      "BAR0 reserved offset reads 0", "DEV_STATUS %#x", rd(A, QNTB_REG_DEV_STATUS));

	/* SPEC §7.2: XLAT validation */
	{
		static const struct { const char *name; u64 addr, size; } bad[] = {
			{ "XLAT misaligned address", 16, BUF_SIZE },
			{ "XLAT size 0", 0, 0 },
			{ "XLAT size not 4K-aligned", 0, 4096 + 512 },
			{ "XLAT size > MW size", 0, 64ULL << 20 },
		};
		u32 b = QNTB_REG_MW_BASE;

		for (i = 0; i < ARRAY_SIZE(bad); i++) {
			u64 addr = win_dma + bad[i].addr;
			u32 st;

			wr(B, b + QNTB_MW_XLAT_CTRL, 0);
			wr(B, b + QNTB_MW_XLAT_ADDR, lower_32_bits(addr));
			wr(B, b + QNTB_MW_XLAT_ADDR + 4, upper_32_bits(addr));
			wr(B, b + QNTB_MW_XLAT_SIZE, lower_32_bits(bad[i].size));
			wr(B, b + QNTB_MW_XLAT_SIZE + 4, upper_32_bits(bad[i].size));
			wr(B, b + QNTB_MW_XLAT_CTRL, 1);
			st = rd(B, b + QNTB_MW_XLAT_STATUS);
			CHECK(st == QNTB_XLAT_ERR && rd(B, b + QNTB_MW_XLAT_CTRL) == 0,
			      bad[i].name, "status %#x", st);
		}
		wr(B, b + QNTB_MW_XLAT_CTRL, 0);
		CHECK(rd(B, b + QNTB_MW_XLAT_STATUS) == 0, "XLAT ENABLE=0 clears ERR",
		      "status %#x", rd(B, b + QNTB_MW_XLAT_STATUS));
		CHECK(setup_window(BUF_SIZE) == 0, "B window again", "rejected");
	}

	/* Recovery: a good copy after all the errors */
	expect_err("copy after errors", 0, src_dma, 8192, 4096, F_DST_MW, 0, 0);

	big_src = dma_alloc_coherent(dev, BIG_SIZE, &big_src_dma, GFP_KERNEL);
	big_dst = dma_alloc_coherent(dev, BIG_SIZE, &big_dst_dma, GFP_KERNEL);
	big_win = dma_alloc_coherent(&B->pdev->dev, BIG_SIZE, &big_win_dma, GFP_KERNEL);
	if (big_src && big_dst && big_win) {
		memset(big_src, 0x5a, BIG_SIZE);
		test_latency(big_src_dma, big_dst_dma);
		test_rewind(big_src_dma, big_dst, big_dst_dma);
		test_teardown(big_src_dma, big_win, big_win_dma);
	} else {
		CHECK(0, "4 MiB buffers", "allocation failed");
	}
	if (big_src)
		dma_free_coherent(dev, BIG_SIZE, big_src, big_src_dma);
	if (big_dst)
		dma_free_coherent(dev, BIG_SIZE, big_dst, big_dst_dma);
	if (big_win)
		dma_free_coherent(&B->pdev->dev, BIG_SIZE, big_win, big_win_dma);

	test_cpu_window();
	test_db64();

	/* The device still answers on both ends */
	CHECK(rd(A, QNTB_REG_MAGIC) == QNTB_MAGIC && rd(B, QNTB_REG_MAGIC) == QNTB_MAGIC,
	      "ntbd alive", "MAGIC lost");

	/* Leave everything stopped */
	wr(A, CH(QNTB_DMA_CTRL), 2);
	for (i = 0; i < 2; i++) {
		wr(&ends[i], QNTB_REG_RESET, QNTB_RESET_KEY);
		barrier_rd(&ends[i]);
	}
}

static int qt_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct end *e;
	int ret;

	if (nends == 2)
		return -EBUSY;
	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;
	ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(64));
	if (ret)
		return ret;
	e = &ends[nends];
	e->regs = pcim_iomap_region(pdev, 0, "qntb_dmatest");
	if (IS_ERR(e->regs))
		return PTR_ERR(e->regs);
	pci_set_master(pdev);
	e->pdev = pdev;
	nends++;
	return 0;
}

static void qt_remove(struct pci_dev *pdev)
{
	pci_clear_master(pdev);
}

static const struct pci_device_id qt_ids[] = {
	{ PCI_DEVICE(QNTB_PCI_VENDOR_ID, QNTB_PCI_DEVICE_ID) },
	{ 0 }
};

static struct pci_driver qt_driver = {
	.name = "qntb_dmatest",
	.id_table = qt_ids,
	.probe = qt_probe,
	.remove = qt_remove,
};

static int __init qt_init(void)
{
	struct device *dev;
	int ret;

	ret = pci_register_driver(&qt_driver);
	if (ret)
		return ret;
	if (nends != 2) {
		pr_err("qntb_dmatest: need two qntb ends, found %d\n", nends);
		pci_unregister_driver(&qt_driver);
		return -ENODEV;
	}
	/* Order: end A is the side whose LINK_STATUS.SIDE bit is 0. */
	if (ioread32(ends[0].regs + QNTB_REG_LINK_STATUS) & QNTB_LINK_SIDE)
		swap(ends[0], ends[1]);

	dev = &A->pdev->dev;
	ring = dma_alloc_coherent(dev, NDESC * sizeof(*ring), &ring_dma, GFP_KERNEL);
	src = dma_alloc_coherent(dev, BUF_SIZE, &src_dma, GFP_KERNEL);
	dst = dma_alloc_coherent(dev, BUF_SIZE, &dst_dma, GFP_KERNEL);
	win = dma_alloc_coherent(&B->pdev->dev, BUF_SIZE, &win_dma, GFP_KERNEL);
	if (ring && src && dst && win)
		run_tests();
	else
		CHECK(0, "buffers", "allocation failed");

	if (ring)
		dma_free_coherent(dev, NDESC * sizeof(*ring), ring, ring_dma);
	if (src)
		dma_free_coherent(dev, BUF_SIZE, src, src_dma);
	if (dst)
		dma_free_coherent(dev, BUF_SIZE, dst, dst_dma);
	if (win)
		dma_free_coherent(&B->pdev->dev, BUF_SIZE, win, win_dma);
	pr_info("qntb_dmatest: SUMMARY %d passed, %d failed\n", passes, fails);
	return 0;
}

static void __exit qt_exit(void)
{
	pci_unregister_driver(&qt_driver);
}

module_init(qt_init);
module_exit(qt_exit);
MODULE_DESCRIPTION("Adversarial test of the qntb DMA engine");
MODULE_LICENSE("GPL");
