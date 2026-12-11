import TearHost

serveTests([AnyTearTest(OutboxTest()), AnyTearTest(DownloadsTest()), AnyTearTest(AccountTest())])
