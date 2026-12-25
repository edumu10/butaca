import json,urllib.request,datetime,time
def q(query,v):
    r=urllib.request.Request("https://apis.justwatch.com/graphql",json.dumps({"query":query,"variables":v}).encode(),{"Content-Type":"application/json"})
    t=time.time()
    try: d=urllib.request.urlopen(r,timeout=20).read()
    except urllib.error.HTTPError as e: d=e.read()
    print(f"  {time.time()-t:.1f}s {len(d)}B"); return json.loads(d)
print("== paquetes ES")
d=q('query P($c:Country!){packages(country:$c,platform:WEB,includeAddons:false){shortName clearName}}',{"c":"ES"})
print([ (p["shortName"],p["clearName"]) for p in (d.get("data") or {}).get("packages",[])] or json.dumps(d)[:600])
N='''query N($country:Country!,$date:Date!,$language:Language!,$filter:TitleFilter,$first:Int!){newTitles(country:$country,date:$date,filter:$filter,first:$first,priceDrops:false){totalCount edges{node{__typename ... on Movie{objectId content(country:$country,language:$language){title originalReleaseYear posterUrl externalIds{imdbId tmdbId}}} ... on Season{objectId content(country:$country,language:$language){title seasonNumber posterUrl} show{content(country:$country,language:$language){title originalReleaseYear posterUrl externalIds{imdbId tmdbId}}}}}}}}'''
for pk in ["nfx","atp","mxx","prv","amp","dnp","mvs","mvp","sst"]:
    for back in (0,1,2):
        day=(datetime.date.today()-datetime.timedelta(back)).isoformat()
        d=q(N,{"country":"ES","date":day,"language":"es","filter":{"packages":[pk]},"first":12})
        if d.get("errors"): print(pk,day,json.dumps(d["errors"])[:500]); break
        n=d["data"]["newTitles"]
        print(pk,day,n["totalCount"],[(e["node"]["__typename"][0],(e["node"].get("show") or e["node"])["content"]["title"],e["node"]["content"].get("seasonNumber"),(e["node"].get("show") or e["node"])["content"]["originalReleaseYear"],(e["node"].get("show") or e["node"])["content"]["externalIds"]["imdbId"]) for e in n["edges"]][:8])
print("poster",json.dumps(d)[:700])
P='''query L($country:Country!,$language:Language!,$filter:TitleFilter,$sort:PopularTitlesSorting!){popularTitles(country:$country,filter:$filter,first:15,sortBy:$sort){edges{node{objectType content(country:$country,language:$language){title originalReleaseYear originalReleaseDate externalIds{imdbId}}}}}}'''
for s in ["TRENDING","RELEASE_YEAR","POPULAR"]:
    d=q(P,{"country":"ES","language":"es","sort":s,"filter":{"packages":["nfx"],"objectTypes":["MOVIE"]}})
    print(s,json.dumps(d["errors"])[:400] if d.get("errors") else [(e["node"]["content"]["title"],e["node"]["content"].get("originalReleaseDate"),e["node"]["content"]["externalIds"]["imdbId"]) for e in d["data"]["popularTitles"]["edges"]])
