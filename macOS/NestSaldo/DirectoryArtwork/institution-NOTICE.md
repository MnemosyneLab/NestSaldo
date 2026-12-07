# Institution artwork

The institution picker ships a 64 px atlas with eight columns. The order of
`institution-catalog.json` is the tile order, left to right and then top to
bottom. The final unused tile is transparent. The bank atlas and its catalog
are independent of this asset set.

Each `tileSHA256` covers the tile's row-major premultiplied 8-bit RGBA pixels.
The catalog test checks these digests against the atlas to catch reordered tiles.

These 39 tiles come from the approved institution-picker handoff
(SHA-256 `4e541ee0ce6db53eb87797d4af6940198175d672632995ea7ba77bf78e318b7f`).
The catalog records the original filename for each tile. SVGs were rasterized
with librsvg at 256 px. All tiles were resized to 64 px with Lanczos filtering
and packed without an added background or additional corner treatment.

Brand marks identify the institution or payment service. Rights in brand marks
remain with their respective owners. Some wallet tiles use the parent app mark,
and EZ-Link uses the historical mark for recognition in older records.

## Reference sources in the handoff

- [Moomoo](https://www.moomoo.com/sg/download), [WeChat Pay](https://pay.wechatpay.cn/wiki/doc/wxfacepay/develop/sdk-logo.html), [Monee](https://www.sea.com/products/monee)
- [Tiger Brokers](https://apps.apple.com/sg/app/id1023600494), [Alipay](https://apps.apple.com/cn/app/id333206289), [OKX](https://apps.apple.com/sg/app/id1327268470), [ZA Bank](https://apps.apple.com/hk/app/id1477150600)
- [CPF Mobile](https://apps.apple.com/sg/app/id389277976), [CPF Board crest](https://www.cpf.gov.sg/service/article/what-does-the-cpf-logo-represent), [Douyin](https://apps.apple.com/cn/app/id1142110895), [JD](https://apps.apple.com/cn/app/id832444218)
- [DBS PayLah!](https://apps.apple.com/sg/app/id878528688), [Grab](https://apps.apple.com/sg/app/id647268330), [GrabPay](https://merchant.grab.com/en-sg/brand-centre/grabpay-online), [YouTrip](https://apps.apple.com/sg/app/id1228562274), [ShopeePay](https://product.shopeepay.com/products/brand-guidelines)
- [Digital yuan](https://apps.apple.com/cn/app/id1571652872), [UnionPay QuickPass](https://apps.apple.com/cn/app/id600273928), [Meituan](https://apps.apple.com/cn/app/id423084029), [Pinduoduo](https://apps.apple.com/cn/app/id1044283059), [QQ](https://apps.apple.com/cn/app/id444934666)
- [SimplyGo](https://apps.apple.com/sg/app/id667933103), [EZ-Link](https://apps.apple.com/sg/app/id582531664), [NETS](https://apps.apple.com/sg/app/id1582745910), [Wise](https://apps.apple.com/sg/app/id612261027), [Revolut](https://apps.apple.com/sg/app/id932493382)

The other tiles use illustrations from the handoff, including the revised
housing provident fund and the self-custody wallet.
