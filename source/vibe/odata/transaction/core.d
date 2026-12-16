module vibe.odata.transaction.core;
import std.exception : enforce, assertThrown;

// One transaction owns a single provider context. Implementations must not
// share a transaction between concurrent tasks. Rollback must be safe after
// a failed commit; providers must document ambiguous commit outcomes.
interface Transaction {
    void commit();
    void rollback();
}
interface TransactionProvider {
    Transaction begin();
}
class TransactionFailure : Exception {
    Exception original;
    Exception rollbackError;
    this(Exception original, Exception rollbackError) {
        this.original = original;
        this.rollbackError = rollbackError;
        super("Transaction failed and rollback could not be confirmed");
    }
}
// The callback must use only resources enlisted in this transaction.
// It must not commit, rollback or perform irreversible external effects.
void inTransaction(TransactionProvider provider, void delegate(Transaction) work) {
    enforce(provider !is null && work !is null, "Missing transaction provider or callback");
    auto tx = provider.begin();
    enforce(tx !is null, "Provider returned no transaction");
    try {
        work(tx);
        tx.commit();
    } catch (Exception original) {
        try tx.rollback();
        catch (Exception rollbackError) {
            throw new TransactionFailure(original, rollbackError);
        }
        throw original;
    }
}
version(unittest) {
    private final class TestTransaction : Transaction {
        int commits, rollbacks;
        bool failCommit, failRollback;
        void commit() {
            ++commits;
            if (failCommit) throw new Exception("commit failed");
        }
        void rollback() {
            ++rollbacks;
            if (failRollback) throw new Exception("rollback failed");
        }
    }
    private final class TestProvider : TransactionProvider {
        TestTransaction tx;
        bool failBegin;
        this() { tx = new TestTransaction; }
        Transaction begin() {
            if (failBegin) throw new Exception("begin failed");
            return tx;
        }
    }
}
unittest {
    auto provider = new TestProvider;
    inTransaction(provider, (Transaction tx) { assert(tx is provider.tx); });
    assert(provider.tx.commits == 1 && provider.tx.rollbacks == 0);
    provider = new TestProvider;
    auto failure = new Exception("work failed");
    try {
        inTransaction(provider, (Transaction tx) { throw failure; });
        assert(false);
    } catch (Exception e) { assert(e is failure); }
    assert(provider.tx.commits == 0 && provider.tx.rollbacks == 1);
    provider = new TestProvider;
    provider.tx.failCommit = true;
    assertThrown(inTransaction(provider, (Transaction tx) {}));
    assert(provider.tx.commits == 1 && provider.tx.rollbacks == 1);
    provider.tx.failRollback = true;
    assertThrown!TransactionFailure(inTransaction(provider, (Transaction tx) {}));
    provider = new TestProvider;
    provider.failBegin = true;
    assertThrown(inTransaction(provider, (Transaction tx) { assert(false); }));
    assert(provider.tx.commits == 0 && provider.tx.rollbacks == 0);
}
