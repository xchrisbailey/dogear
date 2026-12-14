import TearHost

serveTests([
    AnyTearTest(OutboxTest()), AnyTearTest(QueuedMarksTest()), AnyTearTest(DownloadsTest()), AnyTearTest(AccountTest()),
])
