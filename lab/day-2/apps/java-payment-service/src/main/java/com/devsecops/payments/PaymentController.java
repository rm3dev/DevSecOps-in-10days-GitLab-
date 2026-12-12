package com.devsecops.payments;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicLong;

@RestController
@RequestMapping("/api/payments")
public class PaymentController {

    private final List<Payment> payments = new CopyOnWriteArrayList<>(
            List.of(new Payment("pay-1000", "acct-demo", 12500, "SETTLED")));
    private final AtomicLong seq = new AtomicLong(1000);

    @GetMapping("/health")
    public ResponseEntity<String> health() {
        return ResponseEntity.ok("ok");
    }

    @GetMapping
    public List<Payment> list() {
        return payments;
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public Payment create(@RequestBody Payment p) {
        Payment rec = new Payment("pay-" + seq.incrementAndGet(),
                p.account(), p.amountCents(), "PENDING");
        payments.add(rec);
        return rec;
    }

    @GetMapping("/{id}")
    public ResponseEntity<Payment> byId(@PathVariable String id) {
        return payments.stream()
                .filter(p -> p.id().equals(id))
                .findFirst()
                .map(ResponseEntity::ok)
                .orElse(ResponseEntity.notFound().build());
    }
}
