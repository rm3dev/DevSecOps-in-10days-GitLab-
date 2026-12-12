package com.devsecops.payments;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.WebMvcTest;
import org.springframework.test.web.servlet.MockMvc;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@WebMvcTest(PaymentController.class)
class PaymentControllerTest {

    @Autowired
    MockMvc mvc;

    @Test
    void healthReturnsOk() throws Exception {
        mvc.perform(get("/api/payments/health"))
           .andExpect(status().isOk())
           .andExpect(content().string("ok"));
    }

    @Test
    void seedPaymentIsListed() throws Exception {
        mvc.perform(get("/api/payments"))
           .andExpect(status().isOk())
           .andExpect(jsonPath("$[0].id").value("pay-1000"))
           .andExpect(jsonPath("$[0].status").value("SETTLED"));
    }

    @Test
    void unknownIdReturns404() throws Exception {
        mvc.perform(get("/api/payments/pay-nope"))
           .andExpect(status().isNotFound());
    }
}
