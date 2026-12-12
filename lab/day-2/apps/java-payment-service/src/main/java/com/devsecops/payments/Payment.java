package com.devsecops.payments;

public record Payment(String id, String account, long amountCents, String status) {}
