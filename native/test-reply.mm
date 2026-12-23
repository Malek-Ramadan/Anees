// Deterministic policy tests. No weights, tokenizer files or Metal device required.
#include "reply.h"
#include <iostream>

using q4::ReplyBudget;
using Switch = ReplyBudget::Switch;

static void check(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}

static void testCapacity() {
    constexpr unsigned context = 32768;
    check(ReplyBudget::capacity(context, 0) == context, "Empty prompt consumed capacity");
    check(ReplyBudget::capacity(context, 89) == 32679, "Unexpected default reply capacity");
    check(ReplyBudget::capacity(context, 89, 0) == 32679, "Zero limit did not use remaining context");
    check(ReplyBudget::capacity(context, 89, 37) == 37, "Explicit token limit ignored");
    check(ReplyBudget::capacity(context, 32767, 8192) == 1, "Explicit limit exceeded context");
    check(ReplyBudget::capacity(4096, 4000) == 96, "Smaller context ignored");
    for (size_t prompt : {size_t(context), size_t(context)+1, size_t(UINT32_MAX)+90}) {
        bool rejected = false;
        try { (void)ReplyBudget::capacity(context, prompt, 1); }
        catch (const std::length_error &) { rejected = true; }
        check(rejected, "Full or oversized prompt left room for a reply");
    }

    // Keep supplying ordinary text so every available position is exercised.
    std::vector<float> logits(248320, 0.f);
    auto run = [&](bool think, size_t prompt, unsigned limit, unsigned request,
                   unsigned expectedReasoning, unsigned expectedAnswer) {
        const unsigned cap = ReplyBudget::capacity(context, prompt, limit);
        check(cap+prompt <= context && (!limit || cap <= limit), "Reply exceeds a caller bound");
        ReplyBudget b(think, cap, request);
        unsigned transitions = 0, answer = 0, draws = 0;
        for (unsigned i = 0; i < cap; ++i) {
            int id = b.choose(logits.data(), false, [&] { ++draws; return 42; });
            if (Tokenizer::endsThinking(id)) ++transitions;
            else if (!b.reasoning) ++answer;
            b.accept(id, Tokenizer::endsThinking(id) ? "</think>" : "x");
        }
        check(b.used == expectedReasoning && answer == expectedAnswer, "Incorrect long reply allocation");
        check(transitions == unsigned(think) && draws+transitions == cap, "Unexpected boundary or draw count");
        check(!think || (b.hasText && answer >= cap/2), "Reasoning left insufficient answer space");
    };
    run(false, 89, 0, ReplyBudget::defaultReasoning, 0, 32679);
    run(true, 89, 0, ReplyBudget::defaultReasoning, 2048, 30630);
    run(true, 89, 0, UINT32_MAX, 16339, 16339);
    run(true, 89, 15000, 9000, 7499, 7500);
    run(true, 32757, 500, 100, 5, 5);
    run(true, 89, 7, 1, 1, 5);
}

int main() try {
    testCapacity();
    constexpr int open = 248068, close = 248069, text = 42;
    q4::FinalAnswer final(true);
    final.accept(text,"Literal </think> is just text");
    bool incomplete=false;
    try { (void)final.result(); } catch(const std::runtime_error &) { incomplete=true; }
    check(incomplete,"Unfinished reasoning was exposed");
    final.accept(close,"</think>");
    final.accept(text,"code: </thi");
    final.accept(text,"nk>");
    check(final.result()=="code: </think>","Literal code was changed");
    q4::FinalAnswer plain(false);
    plain.accept(open,"<think>");
    plain.accept(text,"hidden");
    plain.accept(close,"</think>");
    plain.accept(text,"answer");
    check(plain.result()=="answer","Unexpected reasoning span was exposed");
    constexpr float masked = -std::numeric_limits<float>::infinity();
    std::vector<float> logits(248320, 0.f);
    auto noDraw = []() -> int { throw std::runtime_error("Forced boundary consumed a draw"); };

    // Use the same effective cap as a turn constrained by output or remaining context.
    for (unsigned cap : {0u, 1u}) {
        bool rejected = false;
        try { ReplyBudget tooShort(true, cap, 10); }
        catch (const std::length_error &) { rejected = true; }
        check(rejected, "Accepted Think without space for both boundary and answer");
    }
    for (unsigned cap = 2; cap <= 17; ++cap) {
        ReplyBudget b(true, cap, 2048);
        for (unsigned i = 0; i < (cap-1)/2; ++i) {
            check(b.choose(logits.data(), false, [] { return text; }) == text, "Budget ended early");
            check(b.used == i, "Unaccepted token counted toward budget");
            b.accept(text, "x");
        }
        check(b.choose(logits.data(), false, noDraw) == close && b.reason == Switch::Limit,
              "Missing forced boundary");
        check(b.reasoning && b.used == (cap-1)/2, "Boundary switched phase before acceptance");
        b.accept(close, "</think>");
        check(!b.reasoning && cap-b.used-1 >= cap/2, "Insufficient answer space");
    }
    check(ReplyBudget::budget(8192, 2048) == 2048, "Ignored requested reasoning budget");
    ReplyBudget zero(true, 16, 0);
    check(zero.choose(logits.data(), false, noDraw) == close, "Zero budget still generated reasoning");

    ReplyBudget requested(true, 16, 5);
    requested.accept(text, "x");
    check(requested.choose(logits.data(), true, noDraw) == close &&
          requested.reason == Switch::Requested, "Answer now did not interrupt reasoning");
    requested.accept(close, "</think>");
    check(!requested.reasoning && requested.used == 1, "Inserted boundary counted as reasoning");

    for (int stop : Tokenizer::stops) {
        ReplyBudget early(true, 16, 5);
        check(early.choose(logits.data(), false, [stop] { return stop; }) == close &&
              early.reason == Switch::EarlyStop, "Early stop failed to enter answer phase");
    }

    ReplyBudget natural(true, 16, 5);
    natural.accept(text, "</think>");
    check(natural.reasoning, "Ordinary text closed reasoning");
    check(natural.choose(logits.data(), false, [] { return close; }) == close &&
          natural.reason == Switch::Natural && natural.reasoning, "Natural boundary mishandled");
    natural.accept(close, "</think>");
    auto answerDraw = [&](bool needsText) {
        std::fill(logits.begin(), logits.end(), 0.f);
        return natural.choose(logits.data(), true, [&] {
            check(logits[open] == masked && logits[close] == masked, "Answer permits reasoning controls");
            for (int id : Tokenizer::stops)
                check(logits[id] == (needsText ? masked : 0.f), "Incorrect answer stop mask");
            check(logits[text] == 0.f, "Masked an ordinary token");
            return needsText ? text : Tokenizer::stops[0];
        });
    };
    check(answerDraw(true) == text, "Repeated Answer now inserted another boundary");
    natural.accept(text, " \n\t");
    check(answerDraw(true) == text, "Whitespace counted as answer text");
    natural.accept(text, "Paris");
    check(Tokenizer::stop(answerDraw(false)), "Could not stop after answer text");

    ReplyBudget off(false, 1, 5);
    std::fill(logits.begin(), logits.end(), 1.f);
    auto original = logits;
    check(off.choose(logits.data(), true, [] { return 248046; }) == 248046 && logits == original,
          "Disabled Think altered sampling");
    off.accept(text, "x");
    check(!off.reasoning && !off.hasText && !off.used, "Disabled Think tracked reasoning");
    std::cout << "Reply capacity, long turns, phase transitions and answer masks passed.\n";
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
