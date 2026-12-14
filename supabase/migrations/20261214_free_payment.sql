-- A "Free" payment choice.
--
-- A free sale is priced like any other: line totals, gross and crew commission
-- are unchanged. Only the payment method says no money was collected, so reports
-- subtract it from net sales and show it on its own.
--
-- Not the same as a promo discount, which lowers gross.

alter type payment_method add value if not exists 'free';
