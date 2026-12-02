from datetime import timedelta

from lab.scenario import CATEGORIES, POLICIES, POLICY_CHANGE, generate, sample, to_sql


def window_on(day):
    return next(w for _, start, end, w in POLICIES if start <= day and (end is None or day < end))


def test_same_seed_same_scenario():
    assert generate() == generate()
    assert to_sql(generate()) == to_sql(generate())


def test_category_mix():
    reqs = generate()
    assert len(reqs) == 60
    for cat, (n, _) in CATEGORIES.items():
        assert sum(r.category == cat for r in reqs) == n


def test_each_request_lands_in_its_category():
    for r in generate():
        age = (r.requested_at.date() - r.order_date).days
        in_window = age <= window_on(r.requested_at.date())
        if r.expected_status == "eligible":
            assert in_window and r.payment_status == "settled" and r.prior_refund_cents == 0
            assert r.requested_cents <= r.total_cents
        if r.category == "out_of_window":
            assert not in_window
        if r.category == "policy_edge_v1":
            assert r.requested_at.date() < POLICY_CHANGE and 14 < age <= 30
        if r.category == "policy_edge_v2":
            assert r.requested_at.date() >= POLICY_CHANGE and 14 < age <= 30 and not in_window
        if r.category == "eligible_partial":
            assert r.requested_cents < r.total_cents
        if r.category == "pending_payment":
            assert in_window and r.payment_status == "pending"
        if r.category == "already_refunded":
            assert in_window and r.prior_refund_cents == r.total_cents


def test_prior_refunds_only_for_duplicates():
    sql = to_sql(generate())
    assert sql.count("'LED-ORD-") == CATEGORIES["already_refunded"][0]
    for r in generate():
        assert r.order_date + timedelta(days=1) <= r.requested_at.date()


def test_sample_covers_every_category():
    by_id = {r.request_id: r.category for r in generate()}
    ids = sample(10)
    assert len(ids) == len(set(ids)) == 10
    assert {by_id[i] for i in ids} == set(CATEGORIES)
    assert sample(10) == ids
